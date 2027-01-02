use crate::model::normalize_route_key;
use flate2::read::GzDecoder;
use serde::de::{self, SeqAccess, Visitor};
use serde::{Deserialize, Deserializer};
use std::collections::HashMap;
use std::ffi::CString;
use std::fmt;
use std::io::Read;

#[derive(Debug, Clone)]
pub struct StopData {
    pub index: u32,
    pub id: String,
    pub code: Option<String>,
    pub name: String,
    pub lat: f64,
    pub lon: f64,
    pub is_metro: bool,
}

#[derive(Debug, Clone)]
pub struct PatternData {
    pub route_id: String,
    pub route_key_id: u32,
    pub short_name: String,
    pub long_name: Option<String>,
    pub color_hex: Option<String>,
    pub route_type: Option<i32>,
    pub direction_id: i32,
    pub headsign: String,
    pub is_metro: bool,
    pub stop_start: u32,
    pub stop_len: u16,
    pub trip_start: u32,
    pub trip_len: u32,
}

#[derive(Debug, Clone)]
pub struct TripMeta {
    pub trip_id: String,
    pub service_mask: u8,
    pub day_bitmask: Option<u16>,
    pub time_offset: u32,
    pub stop_len: u16,
}

impl TripMeta {
    #[inline]
    pub fn runs_on(&self, day_offset: Option<i32>, fallback_mask: u8) -> bool {
        if let (Some(bits), Some(off)) = (self.day_bitmask, day_offset) {
            if (0..14).contains(&off) {
                return (bits & (1u16 << (off as u32))) != 0;
            }
        }
        (self.service_mask & fallback_mask) != 0
    }
}

#[derive(Debug, Clone, Copy)]
pub struct Footpath {
    pub to_stop: u32,
    pub walk_sec: u16,
    pub dist_m: f32,
}

#[derive(Debug, Clone, Copy)]
pub struct StopPatternEntry {
    pub pattern_idx: u32,
    pub stop_pos: u16,
}

/// Data-oriented CSR/SoA timetable representation in contiguous memory.
/// Arrival and departure times are stored as `u16` minutes-since-midnight (0..65535),
/// cutting RAM footprint by ~4-5x compared to Swift `[Int]` arrays and `NSNumber` objects.
pub struct Timetable {
    pub stops: Vec<StopData>,
    pub patterns: Vec<PatternData>,
    pub pattern_stops: Vec<u32>,
    pub trips: Vec<TripMeta>,
    pub trip_arr_mins: Vec<u16>,
    pub trip_dep_mins: Vec<u16>,
    pub footpath_offsets: Vec<u32>,
    pub footpaths: Vec<Footpath>,
    pub stop_pattern_offsets: Vec<u32>,
    pub stop_patterns: Vec<StopPatternEntry>,
    pub stop_id_to_idx: HashMap<String, u32>,
    pub trip_id_to_idx: HashMap<String, u32>,
    pub calendar_start_ymd: Option<String>,
    pub calendar_start_cstr: Option<CString>,
}

impl Timetable {
    pub fn from_bytes(raw: &[u8]) -> Result<Self, String> {
        if raw.len() >= 2 && raw[0] == 0x1f && raw[1] == 0x8b {
            let mut decoder = GzDecoder::new(raw);
            let mut json_bytes = Vec::with_capacity(raw.len().saturating_mul(4));
            decoder
                .read_to_end(&mut json_bytes)
                .map_err(|e| format!("gzip decompress failed: {e}"))?;
            Self::from_json_slice(&json_bytes)
        } else {
            Self::from_json_slice(raw)
        }
    }

    pub fn from_json_slice(json_bytes: &[u8]) -> Result<Self, String> {
        let raw: RawTimetable =
            serde_json::from_slice(json_bytes).map_err(|e| format!("invalid timetable json: {e}"))?;

        let stop_count = raw.stops.len();
        let mut stops = Vec::with_capacity(stop_count);
        let mut stop_id_to_idx = HashMap::with_capacity(stop_count);

        for (idx, row) in raw.stops.into_iter().enumerate() {
            let u_idx = idx as u32;
            stop_id_to_idx.insert(row.id.clone(), u_idx);
            let code = if row.code.is_empty() {
                None
            } else {
                Some(row.code)
            };
            stops.push(StopData {
                index: u_idx,
                id: row.id,
                code,
                name: row.name,
                lat: row.lat,
                lon: row.lon,
                is_metro: row.is_metro == 1,
            });
        }

        let total_stop_refs: usize = raw.patterns.iter().map(|p| p.s.len()).sum();
        let total_trips: usize = raw.patterns.iter().map(|p| p.t.len()).sum();
        let total_time_entries: usize = raw
            .patterns
            .iter()
            .flat_map(|p| p.t.iter())
            .map(|t| t.arr_deltas.len().min(t.dep_deltas.len()))
            .sum();

        let mut patterns = Vec::with_capacity(raw.patterns.len());
        let mut route_key_ids: HashMap<String, u32> = HashMap::new();
        let mut pattern_stops = Vec::with_capacity(total_stop_refs);
        let mut trips = Vec::with_capacity(total_trips);
        let mut trip_arr_mins = Vec::with_capacity(total_time_entries);
        let mut trip_dep_mins = Vec::with_capacity(total_time_entries);
        let mut trip_id_to_idx = HashMap::with_capacity(total_trips);
        let mut per_stop_counts = vec![0u32; stop_count];

        for rp in raw.patterns {
            let stop_start = pattern_stops.len() as u32;
            let stop_len = u16::try_from(rp.s.len()).unwrap_or(u16::MAX);
            for (pos, &raw_s_idx) in rp.s.iter().enumerate() {
                let s_idx = if raw_s_idx >= 0 && (raw_s_idx as usize) < stop_count {
                    raw_s_idx as u32
                } else {
                    u32::MAX
                };
                pattern_stops.push(s_idx);
                if pos < usize::from(stop_len) && s_idx != u32::MAX {
                    per_stop_counts[s_idx as usize] += 1;
                }
            }

            let trip_start = trips.len() as u32;
            let mut trip_len = 0u32;
            for rt in rp.t {
                let time_offset = trip_arr_mins.len() as u32;
                let count = rt.arr_deltas.len().min(rt.dep_deltas.len());
                let mut prev_a = rt.base_dep;
                let mut prev_d = rt.base_dep;
                for i in 0..count {
                    prev_a += rt.arr_deltas[i];
                    prev_d += rt.dep_deltas[i];
                    trip_arr_mins.push(prev_a.clamp(0, i32::from(u16::MAX)) as u16);
                    trip_dep_mins.push(prev_d.clamp(0, i32::from(u16::MAX)) as u16);
                }
                let t_idx = trips.len() as u32;
                trip_id_to_idx.insert(rt.trip_id.clone(), t_idx);
                trips.push(TripMeta {
                    trip_id: rt.trip_id,
                    service_mask: (rt.mask.clamp(0, 255)) as u8,
                    day_bitmask: rt.day_bitmask,
                    time_offset,
                    stop_len: u16::try_from(count).unwrap_or(u16::MAX),
                });
                trip_len += 1;
            }

            let is_metro = rp.rt == Some(1)
                || rp.sn.eq_ignore_ascii_case("M1")
                || rp.r.eq_ignore_ascii_case("M1");
            let norm_key = normalize_route_key(&rp.sn);
            let next_key_id = route_key_ids.len() as u32;
            let route_key_id = *route_key_ids.entry(norm_key).or_insert(next_key_id);

            patterns.push(PatternData {
                route_id: rp.r,
                route_key_id,
                short_name: rp.sn,
                long_name: rp.ln,
                color_hex: rp.c,
                route_type: rp.rt,
                direction_id: rp.d,
                headsign: rp.h.unwrap_or_default(),
                is_metro,
                stop_start,
                stop_len,
                trip_start,
                trip_len,
            });
        }

        // Build CSR stop -> pattern index
        let mut stop_pattern_offsets = Vec::with_capacity(stop_count + 1);
        let mut running = 0u32;
        for &c in &per_stop_counts {
            stop_pattern_offsets.push(running);
            running += c;
        }
        stop_pattern_offsets.push(running);

        let mut stop_patterns = vec![
            StopPatternEntry {
                pattern_idx: 0,
                stop_pos: 0,
            };
            running as usize
        ];
        let mut write_cursors = stop_pattern_offsets[..stop_count].to_vec();

        for (p_idx, p) in patterns.iter().enumerate() {
            let s_slice = &pattern_stops[p.stop_start as usize..(p.stop_start as usize + p.stop_len as usize)];
            for (pos, &s_idx) in s_slice.iter().enumerate() {
                if s_idx == u32::MAX {
                    continue;
                }
                let slot = write_cursors[s_idx as usize] as usize;
                write_cursors[s_idx as usize] += 1;
                stop_patterns[slot] = StopPatternEntry {
                    pattern_idx: p_idx as u32,
                    stop_pos: pos as u16,
                };
            }
        }

        // Build CSR footpaths
        let mut footpath_offsets = Vec::with_capacity(stop_count + 1);
        let total_fp: usize = raw.footpaths.iter().take(stop_count).map(|v| v.len()).sum();
        let mut footpaths = Vec::with_capacity(total_fp);
        for i in 0..stop_count {
            footpath_offsets.push(footpaths.len() as u32);
            if let Some(list) = raw.footpaths.get(i) {
                for row in list {
                    if row.to_stop >= 0 && (row.to_stop as usize) < stop_count {
                        footpaths.push(Footpath {
                            to_stop: row.to_stop as u32,
                            walk_sec: row.walk_sec.clamp(0, i32::from(u16::MAX)) as u16,
                            dist_m: row.dist_m as f32,
                        });
                    }
                }
            }
        }
        footpath_offsets.push(footpaths.len() as u32);

        let calendar_start_cstr = raw
            .cal_start
            .as_deref()
            .and_then(|s| CString::new(s).ok());

        Ok(Self {
            stops,
            patterns,
            pattern_stops,
            trips,
            trip_arr_mins,
            trip_dep_mins,
            footpath_offsets,
            footpaths,
            stop_pattern_offsets,
            stop_patterns,
            stop_id_to_idx,
            trip_id_to_idx,
            calendar_start_ymd: raw.cal_start,
            calendar_start_cstr,
        })
    }

    #[inline]
    pub fn pattern_stop_slice(&self, p_idx: usize) -> &[u32] {
        let p = &self.patterns[p_idx];
        let start = p.stop_start as usize;
        let end = start + p.stop_len as usize;
        &self.pattern_stops[start..end]
    }

    #[inline]
    pub fn pattern_trip_range(&self, p_idx: usize) -> (usize, usize) {
        let p = &self.patterns[p_idx];
        let start = p.trip_start as usize;
        (start, start + p.trip_len as usize)
    }

    #[inline]
    pub fn stop_patterns_for(&self, stop_idx: usize) -> &[StopPatternEntry] {
        let start = self.stop_pattern_offsets[stop_idx] as usize;
        let end = self.stop_pattern_offsets[stop_idx + 1] as usize;
        &self.stop_patterns[start..end]
    }

    #[inline]
    pub fn footpaths_for(&self, stop_idx: usize) -> &[Footpath] {
        let start = self.footpath_offsets[stop_idx] as usize;
        let end = self.footpath_offsets[stop_idx + 1] as usize;
        &self.footpaths[start..end]
    }

    #[inline]
    pub fn trip_dep_min(&self, trip: &TripMeta, pos: usize) -> Option<u16> {
        if pos >= trip.stop_len as usize {
            return None;
        }
        Some(self.trip_dep_mins[trip.time_offset as usize + pos])
    }

    #[inline]
    pub fn trip_arr_min(&self, trip: &TripMeta, pos: usize) -> Option<u16> {
        if pos >= trip.stop_len as usize {
            return None;
        }
        Some(self.trip_arr_mins[trip.time_offset as usize + pos])
    }
}

// MARK: - Zero-DOM serde deserialization for `orari.bin.gz`

#[derive(Deserialize)]
struct RawTimetable {
    #[serde(rename = "calStart", default)]
    cal_start: Option<String>,
    stops: Vec<RawStopRow>,
    patterns: Vec<RawPattern>,
    #[serde(default)]
    footpaths: Vec<Vec<RawFootpathRow>>,
}

#[derive(Deserialize)]
struct RawPattern {
    r: String,
    sn: String,
    #[serde(default)]
    ln: Option<String>,
    #[serde(default)]
    c: Option<String>,
    #[serde(default)]
    rt: Option<i32>,
    d: i32,
    #[serde(default)]
    h: Option<String>,
    s: Vec<i32>,
    t: Vec<RawTripRow>,
}

struct RawStopRow {
    id: String,
    code: String,
    name: String,
    lat: f64,
    lon: f64,
    is_metro: i32,
}

impl<'de> Deserialize<'de> for RawStopRow {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct RowVisitor;
        impl<'de> Visitor<'de> for RowVisitor {
            type Value = RawStopRow;
            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a stop array [id, code, name, lat, lon, isMetro?]")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                let id: String = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(0, &self))?;
                let code: String = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(1, &self))?;
                let name: String = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(2, &self))?;
                let lat: f64 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(3, &self))?;
                let lon: f64 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(4, &self))?;
                let is_metro: Option<i32> = seq.next_element()?.unwrap_or(None);
                while seq.next_element::<de::IgnoredAny>()?.is_some() {}
                Ok(RawStopRow {
                    id,
                    code,
                    name,
                    lat,
                    lon,
                    is_metro: is_metro.unwrap_or(0),
                })
            }
        }
        deserializer.deserialize_seq(RowVisitor)
    }
}

struct RawTripRow {
    trip_id: String,
    mask: i32,
    base_dep: i32,
    arr_deltas: Vec<i32>,
    dep_deltas: Vec<i32>,
    day_bitmask: Option<u16>,
}

impl<'de> Deserialize<'de> for RawTripRow {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct TripVisitor;
        impl<'de> Visitor<'de> for TripVisitor {
            type Value = RawTripRow;
            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a trip array [tripId, mask, baseDep, arrDeltas, depDeltas, dayBitmask?]")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                let trip_id: String = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(0, &self))?;
                let mask: i32 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(1, &self))?;
                let base_dep: i32 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(2, &self))?;
                let arr_deltas: Vec<i32> = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(3, &self))?;
                let dep_deltas: Vec<i32> = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(4, &self))?;
                let day_bitmask: Option<i64> = seq.next_element()?.unwrap_or(None);
                while seq.next_element::<de::IgnoredAny>()?.is_some() {}
                Ok(RawTripRow {
                    trip_id,
                    mask,
                    base_dep,
                    arr_deltas,
                    dep_deltas,
                    day_bitmask: day_bitmask.and_then(|v| u16::try_from(v).ok()),
                })
            }
        }
        deserializer.deserialize_seq(TripVisitor)
    }
}

struct RawFootpathRow {
    to_stop: i32,
    walk_sec: i32,
    dist_m: f64,
}

impl<'de> Deserialize<'de> for RawFootpathRow {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        struct FpVisitor;
        impl<'de> Visitor<'de> for FpVisitor {
            type Value = RawFootpathRow;
            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("a footpath array [toStopIdx, walkSec, distMeters]")
            }
            fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Self::Value, A::Error> {
                let to_stop: i32 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(0, &self))?;
                let walk_sec: i32 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(1, &self))?;
                let dist_m: f64 = seq.next_element()?.ok_or_else(|| de::Error::invalid_length(2, &self))?;
                while seq.next_element::<de::IgnoredAny>()?.is_some() {}
                Ok(RawFootpathRow {
                    to_stop,
                    walk_sec,
                    dist_m,
                })
            }
        }
        deserializer.deserialize_seq(FpVisitor)
    }
}
