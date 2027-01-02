use crate::model::{
    format_minutes_of_day, haversine_meters, normalize_route_key, DeviationsInput,
    OutputDepartureRun, OutputDepartureStopTime, OutputLeg, OutputLine, OutputOption, OutputStop,
    OutputUpcomingDeparture, PlanRequest, QueryTimeMode, RealtimeInput, RoutingWeights,
    StopDeparturesRequest, MAX_TRANSFERS, PREFER_LESS_METRO_RADIUS_METERS,
    PREFER_LESS_TRANSFER_RADIUS_METERS, PREFER_LESS_WALK_RADIUS_METERS, WALKING_SPEED_MPS,
    WALK_DETOUR_FACTOR,
};
use crate::timetable::{PatternData, Timetable};
use std::collections::{BTreeSet, HashMap, HashSet};

const INF_SEC: i32 = i32::MAX / 4;
const MAX_LABELS: usize = 3;

#[derive(Debug, Clone, Copy)]
struct Label {
    arrival_sec: i32,
    stop_idx: u32,
    prev_label_id: i32,
    is_walk: bool,
    pattern_idx: Option<u32>,
    board_stop_pos: u16,
    alight_stop_pos: u16,
    walk_meters: f64,
    cum_walk_m: f32,
    has_dev: bool,
    board_sec: i32,
    delay_sec: Option<i32>,
    is_realtime: bool,
}

#[derive(Debug, Clone, Copy, Default)]
struct BagEntry {
    label_id: i32,
    arrival_sec: i32,
    cum_walk_m: f32,
    has_dev: bool,
}

impl BagEntry {
    #[inline]
    fn dominates(&self, other: &Self) -> bool {
        self.arrival_sec <= other.arrival_sec
            && self.cum_walk_m <= other.cum_walk_m + 30.0
            && (!self.has_dev || other.has_dev)
    }
}

/// Fixed-capacity Pareto frontier per stop (up to `MAX_LABELS` non-dominated labels on
/// `(arrival_sec, cum_walk_m, has_dev)`), stored inline with zero heap allocations.
#[derive(Clone, Copy, Default)]
struct LabelBag {
    entries: [BagEntry; MAX_LABELS],
    len: u8,
}

impl LabelBag {
    #[inline]
    fn clear(&mut self) {
        self.len = 0;
    }

    #[inline]
    fn as_slice(&self) -> &[BagEntry] {
        &self.entries[..usize::from(self.len)]
    }

    #[inline]
    fn min_arrival(&self) -> i32 {
        if self.len == 0 {
            INF_SEC
        } else {
            self.entries[0].arrival_sec
        }
    }

    #[inline]
    fn is_dominated_by_any(&self, cand: &BagEntry) -> bool {
        self.as_slice().iter().any(|ex| ex.dominates(cand))
    }

    /// Inserts `cand` keeping Pareto dominance and sorting by `(arrival_sec, cum_walk_m)`.
    /// Returns `true` if `cand` was accepted into the bag.
    fn insert(&mut self, cand: BagEntry) -> bool {
        if self.is_dominated_by_any(&cand) {
            return false;
        }
        let mut write = 0usize;
        let cur_len = usize::from(self.len);
        for read in 0..cur_len {
            let ex = self.entries[read];
            if !cand.dominates(&ex) {
                self.entries[write] = ex;
                write += 1;
            }
        }
        if write < MAX_LABELS {
            self.entries[write] = cand;
            write += 1;
            self.len = write as u8;
            self.sort_entries();
            return true;
        }
        // Full bag of 3 non-dominated entries: replace the slowest if candidate arrives earlier
        // or walks meaningfully less within 15 min of the fastest arrival.
        let last = self.entries[MAX_LABELS - 1];
        let should_replace = cand.arrival_sec < last.arrival_sec
            || (cand.cum_walk_m + 30.0 < last.cum_walk_m
                && cand.arrival_sec <= self.entries[0].arrival_sec + 900);
        if should_replace {
            self.entries[MAX_LABELS - 1] = cand;
            self.len = MAX_LABELS as u8;
            self.sort_entries();
            return true;
        }
        false
    }

    #[inline]
    fn sort_entries(&mut self) {
        let len = usize::from(self.len);
        self.entries[..len].sort_by(|a, b| {
            a.arrival_sec
                .cmp(&b.arrival_sec)
                .then_with(|| a.cum_walk_m.total_cmp(&b.cum_walk_m))
        });
    }
}

#[derive(Clone, Copy)]
struct ActiveRide {
    trip_idx: u32,
    board_pos: u16,
    board_sec: i32,
    delay_sec: Option<i32>,
    is_rt: bool,
    prev_label_id: i32,
    board_cum_walk_m: f32,
    board_has_dev: bool,
}

struct ScoredOption {
    option: OutputOption,
    arrival_sec: i32,
}

struct AccessStop {
    stop_idx: u32,
    walk_meters: f64,
    walk_sec: i32,
}

#[derive(Clone, Copy)]
struct EgressStop {
    walk_meters: f64,
    walk_sec: i32,
}

/// Pre-indexed GTFS-RT state keyed by `trip_idx` (`u32`) and `stop_idx` (`u32`)
/// plus optional palina `PassaggiRT` live departures keyed by `(stop_idx, route_key_id)`,
/// so the inner RAPTOR loop performs O(1) / O(log N) lookups with zero string cloning.
struct RealtimeIndex {
    is_empty: bool,
    cancelled: HashSet<u32>,
    trip_delay: HashMap<u32, i32>,
    stop_delays: HashMap<u32, HashMap<u32, i32>>,
    stop_delays_by_seq: HashMap<u32, Vec<(u16, i32)>>,
    stop_times_by_seq: HashMap<u32, Vec<(u16, i64)>>,
    skipped_stops: HashMap<u32, HashSet<u32>>,
    stop_live_deps: HashMap<(u32, u32), Vec<i32>>,
}

impl RealtimeIndex {
    fn from_input(input: Option<&RealtimeInput>, tt: &Timetable) -> Self {
        let Some(rt) = input else {
            return Self {
                is_empty: true,
                cancelled: HashSet::new(),
                trip_delay: HashMap::new(),
                stop_delays: HashMap::new(),
                stop_delays_by_seq: HashMap::new(),
                stop_times_by_seq: HashMap::new(),
                skipped_stops: HashMap::new(),
                stop_live_deps: HashMap::new(),
            };
        };

        let mut cancelled = HashSet::with_capacity(rt.cancelled_trip_ids.len());
        for tid in &rt.cancelled_trip_ids {
            if let Some(&t_idx) = tt.trip_id_to_idx.get(tid) {
                cancelled.insert(t_idx);
            }
        }

        let mut trip_delay = HashMap::with_capacity(rt.trip_delays_sec.len());
        for (tid, &d) in &rt.trip_delays_sec {
            if let Some(&t_idx) = tt.trip_id_to_idx.get(tid) {
                trip_delay.insert(t_idx, d);
            }
        }

        let mut stop_delays = HashMap::with_capacity(rt.stop_delays_by_trip.len());
        for (tid, per_stop) in &rt.stop_delays_by_trip {
            if let Some(&t_idx) = tt.trip_id_to_idx.get(tid) {
                let mut map = HashMap::with_capacity(per_stop.len());
                for (sid, &d) in per_stop {
                    if let Some(&s_idx) = tt.stop_id_to_idx.get(sid) {
                        map.insert(s_idx, d);
                    }
                }
                if !map.is_empty() {
                    stop_delays.insert(t_idx, map);
                }
            }
        }

        let mut stop_delays_by_seq = HashMap::with_capacity(rt.stop_delays_by_sequence.len());
        for (tid, per_seq) in &rt.stop_delays_by_sequence {
            if let Some(&t_idx) = tt.trip_id_to_idx.get(tid) {
                let mut vec: Vec<(u16, i32)> = per_seq
                    .iter()
                    .filter_map(|(seq_str, &d)| {
                        let seq: usize = seq_str.parse().ok()?;
                        let pos = u16::try_from(seq.saturating_sub(1)).ok()?;
                        Some((pos, d))
                    })
                    .collect();
                if !vec.is_empty() {
                    vec.sort_unstable_by_key(|&(p, _)| p);
                    stop_delays_by_seq.insert(t_idx, vec);
                }
            }
        }

        let mut stop_times_by_seq = HashMap::with_capacity(rt.stop_times_by_sequence.len());
        for (tid, per_seq) in &rt.stop_times_by_sequence {
            if let Some(&t_idx) = tt.trip_id_to_idx.get(tid) {
                let mut vec: Vec<(u16, i64)> = per_seq
                    .iter()
                    .filter_map(|(seq_str, &t)| {
                        let seq: usize = seq_str.parse().ok()?;
                        let pos = u16::try_from(seq.saturating_sub(1)).ok()?;
                        Some((pos, t))
                    })
                    .collect();
                if !vec.is_empty() {
                    vec.sort_unstable_by_key(|&(p, _)| p);
                    stop_times_by_seq.insert(t_idx, vec);
                }
            }
        }

        let mut skipped_stops = HashMap::with_capacity(rt.skipped_stops_by_trip.len());
        for (tid, sids) in &rt.skipped_stops_by_trip {
            if let Some(&t_idx) = tt.trip_id_to_idx.get(tid) {
                let mut set = HashSet::with_capacity(sids.len());
                for sid in sids {
                    if let Some(&s_idx) = tt.stop_id_to_idx.get(sid) {
                        set.insert(s_idx);
                    }
                }
                if !set.is_empty() {
                    skipped_stops.insert(t_idx, set);
                }
            }
        }

        let mut route_key_to_id: HashMap<String, u32> = HashMap::new();
        for p in &tt.patterns {
            let norm = normalize_route_key(&p.short_name);
            route_key_to_id.entry(norm).or_insert(p.route_key_id);
        }

        let mut stop_live_deps: HashMap<(u32, u32), Vec<i32>> =
            HashMap::with_capacity(rt.stop_live_departures.len() * 2);
        for (sid, by_line) in &rt.stop_live_departures {
            let Some(&s_idx) = tt.stop_id_to_idx.get(sid) else {
                continue;
            };
            for (raw_line, secs) in by_line {
                let norm = normalize_route_key(raw_line);
                let Some(&rk_id) = route_key_to_id.get(&norm) else {
                    continue;
                };
                if secs.is_empty() {
                    continue;
                }
                let entry = stop_live_deps.entry((s_idx, rk_id)).or_default();
                entry.extend_from_slice(secs);
            }
        }
        for vec in stop_live_deps.values_mut() {
            vec.sort_unstable();
            vec.dedup();
        }

        let is_empty = cancelled.is_empty()
            && trip_delay.is_empty()
            && stop_delays.is_empty()
            && stop_delays_by_seq.is_empty()
            && stop_times_by_seq.is_empty()
            && skipped_stops.is_empty()
            && stop_live_deps.is_empty();

        Self {
            is_empty,
            cancelled,
            trip_delay,
            stop_delays,
            stop_delays_by_seq,
            stop_times_by_seq,
            skipped_stops,
            stop_live_deps,
        }
    }

    #[inline]
    fn is_cancelled(&self, pattern: &PatternData, trip_idx: u32) -> bool {
        !pattern.is_metro && !self.is_empty && self.cancelled.contains(&trip_idx)
    }

    #[inline]
    fn is_stop_skipped(&self, pattern: &PatternData, trip_idx: u32, stop_idx: u32) -> bool {
        if pattern.is_metro || self.is_empty {
            return false;
        }
        self.skipped_stops
            .get(&trip_idx)
            .is_some_and(|set| set.contains(&stop_idx))
    }

    #[inline]
    fn live_departures_for(&self, stop_idx: u32, route_key_id: u32) -> Option<&[i32]> {
        if self.is_empty {
            return None;
        }
        self.stop_live_deps
            .get(&(stop_idx, route_key_id))
            .map(Vec::as_slice)
    }

    #[inline]
    fn delay_seconds_at(
        &self,
        pattern: &PatternData,
        trip_idx: u32,
        pos: usize,
        stop_idx: u32,
        sched_sec: i32,
        start_of_day_unix: i64,
    ) -> Option<i32> {
        if pattern.is_metro || self.is_empty {
            return None;
        }
        if let Some(d) = self.stop_delays.get(&trip_idx).and_then(|m| m.get(&stop_idx)) {
            return Some(*d);
        }
        let pos_u16 = u16::try_from(pos).unwrap_or(u16::MAX);
        if let Some(entries) = self.stop_times_by_seq.get(&trip_idx) {
            if let Ok(idx) = entries.binary_search_by_key(&pos_u16, |&(p, _)| p) {
                let abs_unix = entries[idx].1;
                let diff = abs_unix - (start_of_day_unix + i64::from(sched_sec));
                if (-1800..=7200).contains(&diff) {
                    return Some(diff as i32);
                }
            }
        }
        if let Some(entries) = self.stop_delays_by_seq.get(&trip_idx) {
            let part = entries.partition_point(|&(p, _)| p <= pos_u16);
            if part > 0 {
                return Some(entries[part - 1].1);
            }
        }
        self.trip_delay.get(&trip_idx).copied()
    }
}

struct DeviationsIndex<'a> {
    active_routes: HashMap<&'a str, Option<&'a str>>,
    blocked_by_pattern: Vec<bool>,
    blocked_lookup: HashMap<&'a str, HashSet<u32>>,
}

impl<'a> DeviationsIndex<'a> {
    fn from_input(input: Option<&'a DeviationsInput>, tt: &Timetable) -> Self {
        let Some(dev) = input else {
            return Self {
                active_routes: HashMap::new(),
                blocked_by_pattern: Vec::new(),
                blocked_lookup: HashMap::new(),
            };
        };

        let mut active_routes = HashMap::with_capacity(dev.active_routes.len());
        for (rid, reason) in &dev.active_routes {
            active_routes.insert(rid.as_str(), reason.as_deref());
        }

        let mut blocked_lookup = HashMap::with_capacity(dev.blocked_stops_by_route.len());
        for (rid, sids) in &dev.blocked_stops_by_route {
            let mut set = HashSet::with_capacity(sids.len());
            for sid in sids {
                if let Some(&s_idx) = tt.stop_id_to_idx.get(sid) {
                    set.insert(s_idx);
                }
            }
            if !set.is_empty() {
                blocked_lookup.insert(rid.as_str(), set);
            }
        }

        let blocked_by_pattern = tt
            .patterns
            .iter()
            .map(|p| blocked_lookup.contains_key(p.route_id.as_str()))
            .collect();

        Self {
            active_routes,
            blocked_by_pattern,
            blocked_lookup,
        }
    }

    #[inline]
    fn is_stop_blocked(&self, p_idx: usize, route_id: &str, stop_idx: u32) -> bool {
        if self.blocked_by_pattern.is_empty() || !self.blocked_by_pattern[p_idx] {
            return false;
        }
        self.blocked_lookup
            .get(route_id)
            .is_some_and(|set| set.contains(&stop_idx))
    }

    #[inline]
    fn active_reason(&self, route_id: &str) -> (bool, Option<String>) {
        match self.active_routes.get(route_id) {
            Some(reason) => (true, reason.map(ToString::to_string)),
            None => (false, None),
        }
    }

    #[inline]
    fn is_deviated(&self, route_id: &str) -> bool {
        self.active_routes.contains_key(route_id)
    }
}

/// Reusable scratch buffers allocated once per `plan()` call across all range windows.
struct RaptorScratch {
    stop_count: usize,
    arena: Vec<Label>,
    best_transit_bags: Vec<LabelBag>,
    earliest_walk_arr: Vec<i32>,
    round_transit_bags: Vec<LabelBag>,
    round_walk_arr: Vec<i32>,
    walk_label_ids: Vec<i32>,
    marked_bits: Vec<u64>,
    marked_list: Vec<u32>,
    queue_min_pos: Vec<u16>,
    queued_patterns: Vec<u32>,
    dest_candidates: Vec<(u32, i32)>,
}

impl RaptorScratch {
    fn new(stop_count: usize, pattern_count: usize, max_rounds: usize) -> Self {
        let round_count = max_rounds + 1;
        let total_cells = round_count * stop_count;
        let bit_words = stop_count.div_ceil(64);
        Self {
            stop_count,
            arena: Vec::with_capacity(4096),
            best_transit_bags: vec![LabelBag::default(); stop_count],
            earliest_walk_arr: vec![INF_SEC; stop_count],
            round_transit_bags: vec![LabelBag::default(); total_cells],
            round_walk_arr: vec![INF_SEC; total_cells],
            walk_label_ids: vec![-1; total_cells],
            marked_bits: vec![0; bit_words],
            marked_list: Vec::with_capacity(256),
            queue_min_pos: vec![u16::MAX; pattern_count],
            queued_patterns: Vec::with_capacity(256),
            dest_candidates: Vec::with_capacity(64),
        }
    }

    fn reset(&mut self) {
        self.arena.clear();
        for bag in &mut self.best_transit_bags {
            bag.clear();
        }
        self.earliest_walk_arr.fill(INF_SEC);
        for bag in &mut self.round_transit_bags {
            bag.clear();
        }
        self.round_walk_arr.fill(INF_SEC);
        self.walk_label_ids.fill(-1);
        self.clear_marked();
        self.clear_queue();
        self.dest_candidates.clear();
    }

    #[inline]
    fn idx(&self, round: usize, stop_idx: usize) -> usize {
        round * self.stop_count + stop_idx
    }

    #[inline]
    fn push_label(&mut self, label: Label) -> i32 {
        let id = self.arena.len() as i32;
        self.arena.push(label);
        id
    }

    #[inline]
    fn mark_stop(&mut self, stop_idx: u32) {
        let s = stop_idx as usize;
        let word = s >> 6;
        let bit = 1u64 << (s & 63);
        if (self.marked_bits[word] & bit) == 0 {
            self.marked_bits[word] |= bit;
            self.marked_list.push(stop_idx);
        }
    }

    #[inline]
    fn clear_marked(&mut self) {
        for &s in &self.marked_list {
            let word = (s as usize) >> 6;
            self.marked_bits[word] = 0;
        }
        self.marked_list.clear();
    }

    #[inline]
    fn queue_pattern(&mut self, pattern_idx: u32, stop_pos: u16) {
        let p = pattern_idx as usize;
        if self.queue_min_pos[p] == u16::MAX {
            self.queue_min_pos[p] = stop_pos;
            self.queued_patterns.push(pattern_idx);
        } else if stop_pos < self.queue_min_pos[p] {
            self.queue_min_pos[p] = stop_pos;
        }
    }

    #[inline]
    fn clear_queue(&mut self) {
        for &p in &self.queued_patterns {
            self.queue_min_pos[p as usize] = u16::MAX;
        }
        self.queued_patterns.clear();
    }
}

struct WindowContext<'a> {
    req: &'a PlanRequest,
    origin_access: &'a [AccessStop],
    dest_egress: &'a [Option<EgressStop>],
    start_sec: i32,
    query_base_sec: i32,
    start_of_day_unix: i64,
    day_mask: u8,
    day_offset: Option<i32>,
    max_rounds: usize,
    weights: RoutingWeights,
    tt: &'a Timetable,
    rt: &'a RealtimeIndex,
    dev: &'a DeviationsIndex<'a>,
}

pub fn plan_trips(tt: &Timetable, req: &PlanRequest) -> Vec<OutputOption> {
    let stop_count = tt.stops.len();
    if stop_count == 0 {
        return Vec::new();
    }

    let weights = req.weights.unwrap_or_default();
    let walk_radius = if req.prefer_less_walking {
        PREFER_LESS_WALK_RADIUS_METERS.min(weights.default_walk_radius_m)
    } else {
        weights.default_walk_radius_m
    };
    let metro_radius = if req.prefer_less_walking {
        PREFER_LESS_METRO_RADIUS_METERS.min(weights.metro_walk_radius_m)
    } else {
        weights.metro_walk_radius_m
    };
    let max_rounds = req.max_transfers.min(MAX_TRANSFERS) + 1;

    let mut collected: Vec<ScoredOption> = Vec::new();

    // Direct walk-only option for short trips (<= 1800m straight-line).
    let direct_dist = haversine_meters(req.origin_lat, req.origin_lon, req.dest_lat, req.dest_lon);
    if direct_dist <= 1800.0 {
        let road_dist = direct_dist * WALK_DETOUR_FACTOR;
        let walk_sec = ((road_dist / WALKING_SPEED_MPS).ceil() as i32).max(60);
        let walk_weight = if req.prefer_less_walking {
            weights.walk_weight_prefer_less
        } else {
            weights.walk_weight_normal
        };
        let walk_score = f64::from(walk_sec) / 60.0 + road_dist / walk_weight;
        let dep_sec = if req.time_mode == QueryTimeMode::ArriveBy {
            (req.query_sec - walk_sec).max(0)
        } else {
            req.query_sec
        };
        let arr_sec = dep_sec + walk_sec;
        collected.push(ScoredOption {
            option: OutputOption {
                id: format!("walk-only-{}", road_dist as i64),
                legs: vec![OutputLeg {
                    leg_type: "walk",
                    from_name: req.origin_name.clone(),
                    to_name: req.dest_name.clone(),
                    from_stop: None,
                    to_stop: None,
                    line: None,
                    alternative_lines: Vec::new(),
                    direction_id: None,
                    headsign: None,
                    points_lat: vec![req.origin_lat, req.dest_lat],
                    points_lon: vec![req.origin_lon, req.dest_lon],
                    distance_meters: road_dist,
                    duration_seconds: walk_sec,
                    wait_seconds: 0,
                    scheduled_departure_unix: None,
                    scheduled_arrival_unix: None,
                    departure_time_label: None,
                    stop_count: 0,
                    is_realtime: false,
                    realtime_delay_seconds: None,
                    is_metro_static: false,
                    has_deviation: false,
                    deviation_summary: None,
                    upcoming_departures: Vec::new(),
                }],
                total_duration_seconds: walk_sec,
                total_walk_meters: road_dist,
                transfers: 0,
                has_any_deviation: false,
                has_skipped_stop: false,
                score_minutes: walk_score,
                departure_unix: req.start_of_day_unix + i64::from(dep_sec),
                arrival_unix: req.start_of_day_unix + i64::from(arr_sec),
            },
            arrival_sec: arr_sec,
        });
    }

    let mut origin_access: Vec<AccessStop> = Vec::new();
    let mut dest_egress: Vec<Option<EgressStop>> = vec![None; stop_count];
    let mut has_dest_egress = false;

    for stop in &tt.stops {
        let max_r = if stop.is_metro { metro_radius } else { walk_radius };
        let d_origin = haversine_meters(req.origin_lat, req.origin_lon, stop.lat, stop.lon);
        if d_origin <= max_r {
            let road = if d_origin < 15.0 {
                d_origin
            } else {
                d_origin * WALK_DETOUR_FACTOR
            };
            let base_sec = if d_origin < 15.0 {
                0
            } else {
                ((road / WALKING_SPEED_MPS).ceil() as i32).max(30)
            };
            let metro_pen = if stop.is_metro && d_origin >= 15.0 {
                weights.metro_access_penalty_sec
            } else {
                0
            };
            origin_access.push(AccessStop {
                stop_idx: stop.index,
                walk_meters: road,
                walk_sec: base_sec + metro_pen,
            });
        }

        let d_dest = haversine_meters(stop.lat, stop.lon, req.dest_lat, req.dest_lon);
        if d_dest <= max_r {
            let road = if d_dest < 15.0 {
                d_dest
            } else {
                d_dest * WALK_DETOUR_FACTOR
            };
            let base_sec = if d_dest < 15.0 {
                0
            } else {
                ((road / WALKING_SPEED_MPS).ceil() as i32).max(30)
            };
            let metro_pen = if stop.is_metro && d_dest >= 15.0 {
                weights.metro_access_penalty_sec
            } else {
                0
            };
            dest_egress[stop.index as usize] = Some(EgressStop {
                walk_meters: road,
                walk_sec: base_sec + metro_pen,
            });
            has_dest_egress = true;
        }
    }

    if origin_access.is_empty() {
        let mut nearest: Vec<(u32, f64, bool)> = tt
            .stops
            .iter()
            .map(|s| (s.index, haversine_meters(req.origin_lat, req.origin_lon, s.lat, s.lon), s.is_metro))
            .collect();
        nearest.sort_by(|a, b| a.1.total_cmp(&b.1));
        for (stop_idx, d, is_metro) in nearest.into_iter().take(4) {
            let road = d * WALK_DETOUR_FACTOR;
            let sec = ((road / WALKING_SPEED_MPS).ceil() as i32).max(30)
                + if is_metro { weights.metro_access_penalty_sec } else { 0 };
            origin_access.push(AccessStop {
                stop_idx,
                walk_meters: road,
                walk_sec: sec,
            });
        }
    }

    if !has_dest_egress {
        let mut nearest: Vec<(u32, f64, bool)> = tt
            .stops
            .iter()
            .map(|s| (s.index, haversine_meters(s.lat, s.lon, req.dest_lat, req.dest_lon), s.is_metro))
            .collect();
        nearest.sort_by(|a, b| a.1.total_cmp(&b.1));
        for (stop_idx, d, is_metro) in nearest.into_iter().take(4) {
            let road = d * WALK_DETOUR_FACTOR;
            let sec = ((road / WALKING_SPEED_MPS).ceil() as i32).max(30)
                + if is_metro { weights.metro_access_penalty_sec } else { 0 };
            dest_egress[stop_idx as usize] = Some(EgressStop {
                walk_meters: road,
                walk_sec: sec,
            });
            has_dest_egress = true;
        }
    }

    if origin_access.is_empty() || !has_dest_egress {
        let opts: Vec<OutputOption> = collected.into_iter().map(|s| s.option).collect();
        return deduplicate_and_sort(opts);
    }

    let rt_index = RealtimeIndex::from_input(req.realtime.as_ref(), tt);
    let dev_index = DeviationsIndex::from_input(req.deviations.as_ref(), tt);
    let mut scratch = RaptorScratch::new(stop_count, tt.patterns.len(), max_rounds);

    let window_starts: Vec<i32> = if req.time_mode == QueryTimeMode::ArriveBy {
        let mut seen = HashSet::new();
        [-95, -75, -55, -40, -28, -18, -10]
            .into_iter()
            .map(|m| (req.query_sec + m * 60).max(0))
            .filter(|&w| seen.insert(w))
            .collect()
    } else {
        vec![0, 4, 9, 16, 25]
            .into_iter()
            .map(|m| req.query_sec + m * 60)
            .collect()
    };

    for win_start_sec in window_starts {
        let ctx = WindowContext {
            req,
            origin_access: &origin_access,
            dest_egress: &dest_egress,
            start_sec: win_start_sec,
            query_base_sec: req.query_sec,
            start_of_day_unix: req.start_of_day_unix,
            day_mask: req.day_mask,
            day_offset: req.day_offset,
            max_rounds,
            weights,
            tt,
            rt: &rt_index,
            dev: &dev_index,
        };
        let pass = run_single_window(&ctx, &mut scratch);
        for item in pass {
            if req.time_mode == QueryTimeMode::ArriveBy && item.arrival_sec > req.query_sec {
                continue;
            }
            collected.push(item);
        }
    }

    // Midnight wraparound (00:00..02:00): match yesterday's trips encoded >= 24:00 (1440+ min).
    if req.query_sec < 2 * 3600 {
        if let (Some(y_start), Some(y_mask)) = (req.yesterday_start_of_day_unix, req.yesterday_day_mask) {
            let y_base_sec = req.query_sec + 24 * 3600;
            let night_starts: Vec<i32> = if req.time_mode == QueryTimeMode::ArriveBy {
                [-60, -40, -25, -12]
                    .into_iter()
                    .map(|m| y_base_sec + m * 60)
                    .collect()
            } else {
                [0, 6, 14]
                    .into_iter()
                    .map(|m| y_base_sec + m * 60)
                    .collect()
            };
            for win_start_sec in night_starts {
                let ctx = WindowContext {
                    req,
                    origin_access: &origin_access,
                    dest_egress: &dest_egress,
                    start_sec: win_start_sec,
                    query_base_sec: y_base_sec,
                    start_of_day_unix: y_start,
                    day_mask: y_mask,
                    day_offset: req.yesterday_day_offset,
                    max_rounds,
                    weights,
                    tt,
                    rt: &rt_index,
                    dev: &dev_index,
                };
                let pass = run_single_window(&ctx, &mut scratch);
                for item in pass {
                    if req.time_mode == QueryTimeMode::ArriveBy && item.arrival_sec > y_base_sec {
                        continue;
                    }
                    collected.push(item);
                }
            }
        }
    }

    let grouped = group_equivalent_options(collected);
    let opts: Vec<OutputOption> = grouped.into_iter().map(|s| s.option).collect();
    prune_dominated_options(deduplicate_and_sort(opts))
}

#[inline]
fn active_ride_dep_at_pos(
    ctx: &WindowContext<'_>,
    pattern: &PatternData,
    ride: &ActiveRide,
    cur_pos: usize,
    raw_s_idx: u32,
) -> i32 {
    let trip = &ctx.tt.trips[ride.trip_idx as usize];
    let Some(dep_min) = ctx.tt.trip_dep_min(trip, cur_pos) else {
        return INF_SEC;
    };
    let sched_sec = i32::from(dep_min) * 60;
    let delay = ctx
        .rt
        .delay_seconds_at(
            pattern,
            ride.trip_idx,
            cur_pos,
            raw_s_idx,
            sched_sec,
            ctx.start_of_day_unix,
        )
        .or(ride.delay_sec);
    sched_sec + delay.unwrap_or(0)
}

#[inline]
fn chain_uses_route(
    scratch: &RaptorScratch,
    tt: &Timetable,
    mut label_id: i32,
    route_key_id: u32,
    route_id: &str,
) -> bool {
    let mut steps = 0;
    while label_id >= 0 && steps < 16 {
        steps += 1;
        let lbl = scratch.arena[label_id as usize];
        if !lbl.is_walk {
            if let Some(p_idx) = lbl.pattern_idx {
                let p = &tt.patterns[p_idx as usize];
                if p.route_key_id == route_key_id || p.route_id == route_id {
                    return true;
                }
            }
        }
        label_id = lbl.prev_label_id;
    }
    false
}

#[allow(clippy::too_many_arguments)]
fn insert_active_ride(
    rides: &mut [Option<ActiveRide>; MAX_LABELS],
    len: &mut usize,
    cand: ActiveRide,
    cur_pos: usize,
    raw_s_idx: u32,
    ctx: &WindowContext<'_>,
    pattern: &PatternData,
) {
    // Compare trips by their effective departure at `cur_pos` (NOT `ex.board_sec` from an earlier stop).
    let mut deps_at_pos = [INF_SEC; MAX_LABELS];
    for (idx, slot) in rides.iter().take(*len).enumerate() {
        if let Some(ex) = slot {
            let ex_dep_at_pos = if ex.trip_idx == cand.trip_idx {
                cand.board_sec
            } else {
                active_ride_dep_at_pos(ctx, pattern, ex, cur_pos, raw_s_idx)
            };
            deps_at_pos[idx] = ex_dep_at_pos;
            let ex_earlier_or_equal = ex_dep_at_pos <= cand.board_sec;
            if ex_earlier_or_equal
                && ex.board_cum_walk_m <= cand.board_cum_walk_m + 30.0
                && (!ex.board_has_dev || cand.board_has_dev)
            {
                return;
            }
        }
    }

    // Remove existing rides dominated by `cand` at `cur_pos`.
    let mut write = 0usize;
    let mut last_dep_at_pos = INF_SEC;
    for read in 0..*len {
        if let Some(ex) = rides[read] {
            let ex_dep_at_pos = deps_at_pos[read];
            let cand_dominates = cand.board_sec <= ex_dep_at_pos
                && cand.board_cum_walk_m <= ex.board_cum_walk_m + 30.0
                && (!cand.board_has_dev || ex.board_has_dev);
            if !cand_dominates {
                rides[write] = Some(ex);
                last_dep_at_pos = ex_dep_at_pos;
                write += 1;
            }
        }
    }
    if write < MAX_LABELS {
        rides[write] = Some(cand);
        *len = write + 1;
    } else if let Some(last) = rides[MAX_LABELS - 1] {
        if cand.board_sec < last_dep_at_pos || cand.board_cum_walk_m + 30.0 < last.board_cum_walk_m {
            rides[MAX_LABELS - 1] = Some(cand);
        }
    }
}

fn run_single_window(ctx: &WindowContext<'_>, scratch: &mut RaptorScratch) -> Vec<ScoredOption> {
    scratch.reset();

    for access in ctx.origin_access {
        let s_idx = access.stop_idx as usize;
        let arr = ctx.start_sec + access.walk_sec;
        let cell = scratch.idx(0, s_idx);
        if arr < scratch.round_walk_arr[cell] {
            scratch.round_walk_arr[cell] = arr;
            if arr < scratch.earliest_walk_arr[s_idx] {
                scratch.earliest_walk_arr[s_idx] = arr;
            }
            let lbl_id = scratch.push_label(Label {
                arrival_sec: arr,
                stop_idx: access.stop_idx,
                prev_label_id: -1,
                is_walk: true,
                pattern_idx: None,
                board_stop_pos: 0,
                alight_stop_pos: 0,
                walk_meters: access.walk_meters,
                cum_walk_m: access.walk_meters as f32,
                has_dev: false,
                board_sec: ctx.start_sec,
                delay_sec: None,
                is_realtime: false,
            });
            scratch.walk_label_ids[cell] = lbl_id;
            scratch.mark_stop(access.stop_idx);
        }
    }

    let mut collected_options: Vec<ScoredOption> = Vec::new();
    let min_transfer_sec = ctx.weights.min_transfer_minutes.max(0) * 60;
    let dest_slack_sec = if ctx.req.avoid_deviations {
        ctx.weights.dest_slack_sec.max(900)
    } else {
        ctx.weights.dest_slack_sec
    };

    for k in 1..=ctx.max_rounds {
        scratch.clear_queue();
        for i in 0..scratch.marked_list.len() {
            let stop_idx = scratch.marked_list[i] as usize;
            for entry in ctx.tt.stop_patterns_for(stop_idx) {
                scratch.queue_pattern(entry.pattern_idx, entry.stop_pos);
            }
        }
        scratch.clear_marked();
        scratch.dest_candidates.clear();
        scratch.queued_patterns.sort_unstable();

        let q_len = scratch.queued_patterns.len();
        for qi in 0..q_len {
            let p_idx = scratch.queued_patterns[qi] as usize;
            let start_pos = scratch.queue_min_pos[p_idx] as usize;
            let pattern = &ctx.tt.patterns[p_idx];
            let pattern_is_dev = ctx.dev.is_deviated(&pattern.route_id);
            let stop_slice = ctx.tt.pattern_stop_slice(p_idx);

            let mut active_rides: [Option<ActiveRide>; MAX_LABELS] = [None; MAX_LABELS];
            let mut active_len: usize = 0;

            for (pos, &raw_s_idx) in stop_slice.iter().enumerate().skip(start_pos) {
                if raw_s_idx == u32::MAX {
                    continue;
                }
                let s_idx = raw_s_idx as usize;
                let stop_blocked = ctx.dev.is_stop_blocked(p_idx, &pattern.route_id, raw_s_idx);

                // 1. Alight from every active ride on this pattern (McRAPTOR multi-criteria)
                if active_len > 0 && !stop_blocked {
                    for &ride in active_rides.iter().take(active_len).flatten() {
                        if pos <= usize::from(ride.board_pos) {
                            continue;
                        }
                        let trip = &ctx.tt.trips[ride.trip_idx as usize];
                        if ctx.rt.is_stop_skipped(pattern, ride.trip_idx, raw_s_idx) {
                            continue;
                        }
                        let Some(arr_min) = ctx.tt.trip_arr_min(trip, pos) else {
                            continue;
                        };
                        let sched_arr_sec = i32::from(arr_min) * 60;
                        let delay = ctx
                            .rt
                            .delay_seconds_at(
                                pattern,
                                ride.trip_idx,
                                pos,
                                raw_s_idx,
                                sched_arr_sec,
                                ctx.start_of_day_unix,
                            )
                            .or(ride.delay_sec);
                        let arr_sec = sched_arr_sec + delay.unwrap_or(0);
                        if arr_sec < ride.board_sec {
                            continue;
                        }

                        let has_dev = ride.board_has_dev || pattern_is_dev;
                        let cum_walk = ride.board_cum_walk_m;
                        let min_best_arr = scratch.best_transit_bags[s_idx].min_arrival();
                        let best_cell = &scratch.best_transit_bags[s_idx];

                        let mut lbl_id: Option<i32> = None;
                        let wants_dest =
                            ctx.dest_egress[s_idx].is_some() && arr_sec <= min_best_arr + dest_slack_sec;

                        // Check McRAPTOR Pareto dominance against best bag for stop s_idx.
                        let probe = BagEntry {
                            label_id: 0,
                            arrival_sec: arr_sec,
                            cum_walk_m: cum_walk,
                            has_dev,
                        };
                        let not_dominated = !best_cell.is_dominated_by_any(&probe);

                        if wants_dest || not_dominated {
                            let new_id = scratch.push_label(Label {
                                arrival_sec: arr_sec,
                                stop_idx: raw_s_idx,
                                prev_label_id: ride.prev_label_id,
                                is_walk: false,
                                pattern_idx: Some(p_idx as u32),
                                board_stop_pos: ride.board_pos,
                                alight_stop_pos: pos as u16,
                                walk_meters: 0.0,
                                cum_walk_m: cum_walk,
                                has_dev,
                                board_sec: ride.board_sec,
                                delay_sec: ride.delay_sec.or(delay),
                                is_realtime: !pattern.is_metro && (ride.is_rt || delay.is_some()),
                            });
                            lbl_id = Some(new_id);
                        }

                        if wants_dest {
                            if let Some(id) = lbl_id {
                                scratch.dest_candidates.push((raw_s_idx, id));
                            }
                        }

                        if not_dominated {
                            if let Some(id) = lbl_id {
                                let entry = BagEntry {
                                    label_id: id,
                                    arrival_sec: arr_sec,
                                    cum_walk_m: cum_walk,
                                    has_dev,
                                };
                                if scratch.best_transit_bags[s_idx].insert(entry) {
                                    let cell = scratch.idx(k, s_idx);
                                    scratch.round_transit_bags[cell].insert(entry);
                                    scratch.mark_stop(raw_s_idx);
                                }
                            }
                        }
                    }
                }

                // 2. Try boarding trips at `pos` from round `k - 1` (all Pareto transit labels + walk label)
                if !stop_blocked {
                    let prev_cell = scratch.idx(k - 1, s_idx);
                    let buffer = if k > 1 { min_transfer_sec } else { 0 };

                    // Copy up to 4 candidate boardings (max 3 transit + 1 walk) from `prev_cell`
                    let mut board_cands: [(i32, i32, f32, bool); MAX_LABELS + 1] =
                        [(0, 0, 0.0, false); MAX_LABELS + 1];
                    let mut bc_len = 0usize;

                    for entry in scratch.round_transit_bags[prev_cell].as_slice() {
                        board_cands[bc_len] = (
                            entry.arrival_sec + buffer,
                            entry.label_id,
                            entry.cum_walk_m,
                            entry.has_dev,
                        );
                        bc_len += 1;
                    }
                    let walk_id = scratch.walk_label_ids[prev_cell];
                    if walk_id >= 0 {
                        let w_lbl = scratch.arena[walk_id as usize];
                        board_cands[bc_len] = (
                            w_lbl.arrival_sec,
                            walk_id,
                            w_lbl.cum_walk_m,
                            w_lbl.has_dev,
                        );
                        bc_len += 1;
                    }

                    for &(cand_sec, prev_id, cum_walk_m, has_dev) in &board_cands[..bc_len] {
                        // Never board the same line/route already ridden earlier in this chain
                        // (eliminates nonsensical M1 -> M1, X -> X, and A -> B -> A route loops).
                        if k > 1
                            && chain_uses_route(
                                scratch,
                                ctx.tt,
                                prev_id,
                                pattern.route_key_id,
                                &pattern.route_id,
                            )
                        {
                            continue;
                        }
                        if let Some((found_t_idx, eff_dep_sec, delay_sec, is_live)) =
                            find_earliest_trip(
                                ctx.tt,
                                p_idx,
                                pos,
                                raw_s_idx,
                                cand_sec,
                                ctx.start_of_day_unix,
                                ctx.req.start_of_day_unix,
                                ctx.day_offset,
                                ctx.day_mask,
                                ctx.rt,
                            )
                        {
                            let ride = ActiveRide {
                                trip_idx: found_t_idx,
                                board_pos: pos as u16,
                                board_sec: eff_dep_sec,
                                delay_sec,
                                is_rt: !pattern.is_metro && is_live,
                                prev_label_id: prev_id,
                                board_cum_walk_m: cum_walk_m,
                                board_has_dev: has_dev,
                            };
                            insert_active_ride(
                                &mut active_rides,
                                &mut active_len,
                                ride,
                                pos,
                                raw_s_idx,
                                ctx,
                                pattern,
                            );
                        }
                    }
                }
            }
        }

        // Capture all destination candidates reached in round k before expanding footpaths.
        for i in 0..scratch.dest_candidates.len() {
            let (dest_s_idx, final_label_id) = scratch.dest_candidates[i];
            let Some(egress) = ctx.dest_egress[dest_s_idx as usize] else {
                continue;
            };
            if let Some(opt) = reconstruct_option(ctx, scratch, final_label_id, dest_s_idx, egress) {
                collected_options.push(opt);
            }
        }

        // Expand footpaths between stops for transfers in the next round.
        if k < ctx.max_rounds {
            let max_transfer_walk_m = if ctx.req.prefer_less_walking {
                PREFER_LESS_TRANSFER_RADIUS_METERS.min(ctx.weights.transfer_walk_radius_m)
            } else {
                ctx.weights.transfer_walk_radius_m
            };
            let mut transit_marked = scratch.marked_list.clone();
            transit_marked.sort_unstable();
            for raw_s_idx in transit_marked {
                let s_idx = raw_s_idx as usize;
                let base_cell = scratch.idx(k, s_idx);
                let bag = scratch.round_transit_bags[base_cell];
                if bag.len == 0 {
                    continue;
                }
                for fp in ctx.tt.footpaths_for(s_idx) {
                    if f64::from(fp.dist_m) > max_transfer_walk_m {
                        continue;
                    }
                    let walk_s = i32::from(fp.walk_sec).max(30);
                    let to_idx = fp.to_stop as usize;
                    let to_cell = scratch.idx(k, to_idx);
                    // Prefer earliest transit label at s_idx (slot 0) to expand transfer footpaths.
                    let base = bag.entries[0];
                    let arr = base.arrival_sec + walk_s;
                    let min_transit_dest = scratch.best_transit_bags[to_idx].min_arrival();
                    if arr < scratch.round_walk_arr[to_cell]
                        && arr < scratch.earliest_walk_arr[to_idx]
                        && arr < min_transit_dest
                    {
                        scratch.round_walk_arr[to_cell] = arr;
                        scratch.earliest_walk_arr[to_idx] = arr;
                        let lbl_id = scratch.push_label(Label {
                            arrival_sec: arr,
                            stop_idx: fp.to_stop,
                            prev_label_id: base.label_id,
                            is_walk: true,
                            pattern_idx: None,
                            board_stop_pos: 0,
                            alight_stop_pos: 0,
                            walk_meters: f64::from(fp.dist_m),
                            cum_walk_m: base.cum_walk_m + fp.dist_m,
                            has_dev: base.has_dev,
                            board_sec: base.arrival_sec,
                            delay_sec: None,
                            is_realtime: false,
                        });
                        scratch.walk_label_ids[to_cell] = lbl_id;
                        scratch.mark_stop(fp.to_stop);
                    }
                }
            }
        }
    }

    collected_options
}

#[allow(clippy::too_many_arguments)]
fn find_earliest_trip(
    tt: &Timetable,
    p_idx: usize,
    stop_pos: usize,
    stop_idx: u32,
    earliest_sec: i32,
    start_of_day_unix: i64,
    req_start_of_day_unix: i64,
    day_offset: Option<i32>,
    day_mask: u8,
    rt: &RealtimeIndex,
) -> Option<(u32, i32, Option<i32>, bool)> {
    let pattern = &tt.patterns[p_idx];
    let (trip_start, trip_end) = tt.pattern_trip_range(p_idx);
    let trip_count = trip_end - trip_start;
    if trip_count == 0 {
        return None;
    }

    let max_dep_sec = earliest_sec + 120 * 60;
    let mut start_offset = 0usize;

    if trip_count > 8 {
        let first_dep = tt.trip_dep_min(&tt.trips[trip_start], stop_pos);
        let last_dep = tt.trip_dep_min(&tt.trips[trip_end - 1], stop_pos);
        if let (Some(f), Some(l)) = (first_dep, last_dep) {
            if f <= l {
                let min_sched_sec = earliest_sec - 600;
                let mut lo = 0usize;
                let mut hi = trip_count - 1;
                start_offset = trip_count;
                while lo <= hi {
                    let mid = (lo + hi) >> 1;
                    if let Some(m_dep) = tt.trip_dep_min(&tt.trips[trip_start + mid], stop_pos) {
                        if i32::from(m_dep) * 60 >= min_sched_sec {
                            start_offset = mid;
                            if mid == 0 {
                                break;
                            }
                            hi = mid - 1;
                        } else {
                            lo = mid + 1;
                        }
                    } else {
                        lo = mid + 1;
                    }
                }
            }
        }
    }

    let mut best_any: Option<(u32, i32, Option<i32>)> = None;
    let mut best_live: Option<(u32, i32, i32)> = None;

    for t_idx in (trip_start + start_offset)..trip_end {
        let trip = &tt.trips[t_idx];
        let Some(dep_min) = tt.trip_dep_min(trip, stop_pos) else {
            continue;
        };
        if !trip.runs_on(day_offset, day_mask) {
            continue;
        }
        let t_u32 = t_idx as u32;
        if rt.is_cancelled(pattern, t_u32) || rt.is_stop_skipped(pattern, t_u32, stop_idx) {
            continue;
        }
        let sched_sec = i32::from(dep_min) * 60;
        if start_offset > 0 && sched_sec > max_dep_sec + 600 {
            break;
        }
        let delay = rt.delay_seconds_at(
            pattern,
            t_u32,
            stop_pos,
            stop_idx,
            sched_sec,
            start_of_day_unix,
        );
        let eff_dep = sched_sec + delay.unwrap_or(0);
        if eff_dep >= earliest_sec && eff_dep <= max_dep_sec {
            if best_any.is_none_or(|(_, b, _)| eff_dep < b) {
                best_any = Some((t_u32, eff_dep, delay));
            }
            if let Some(d) = delay {
                if !pattern.is_metro && best_live.is_none_or(|(_, b, _)| eff_dep < b) {
                    best_live = Some((t_u32, eff_dep, d));
                }
            }
        }
    }

    // Also match pre-fetched palina `PassaggiRT` live departures directly into RAPTOR.
    if !pattern.is_metro {
        if let Some(live_secs) = rt.live_departures_for(stop_idx, pattern.route_key_id) {
            let shift_sec = (req_start_of_day_unix - start_of_day_unix) as i32;
            let palina_max = earliest_sec + 75 * 60;
            for &raw_live_sec in live_secs {
                let live_sec = raw_live_sec + shift_sec;
                if live_sec < earliest_sec || live_sec > palina_max {
                    continue;
                }
                let mut best_match: Option<(u32, i32, i32)> = None; // (trip_idx, abs_diff, sched_sec)
                for t_idx in trip_start..trip_end {
                    let trip = &tt.trips[t_idx];
                    if !trip.runs_on(day_offset, day_mask) {
                        continue;
                    }
                    let Some(dep_min) = tt.trip_dep_min(trip, stop_pos) else {
                        continue;
                    };
                    let t_u32 = t_idx as u32;
                    if rt.is_cancelled(pattern, t_u32)
                        || rt.is_stop_skipped(pattern, t_u32, stop_idx)
                    {
                        continue;
                    }
                    let sched_sec = i32::from(dep_min) * 60;
                    let diff = (sched_sec - live_sec).abs();
                    if diff <= 25 * 60 && best_match.is_none_or(|(_, bd, _)| diff < bd) {
                        best_match = Some((t_u32, diff, sched_sec));
                    }
                }
                if let Some((m_trip, _, m_sched)) = best_match {
                    let eff_delay = live_sec - m_sched;
                    if best_live.is_none_or(|(_, b, _)| live_sec < b) {
                        best_live = Some((m_trip, live_sec, eff_delay));
                    }
                    break;
                }
            }
        }
    }

    if let Some((lt, ldep, ldelay)) = best_live {
        if let Some((at, adep, adelay)) = best_any {
            if ldep <= adep + 15 * 60 {
                return Some((lt, ldep, Some(ldelay), true));
            }
            return Some((at, adep, adelay, adelay.is_some()));
        }
        return Some((lt, ldep, Some(ldelay), true));
    }

    best_any.map(|(t, dep, d)| (t, dep, d, d.is_some()))
}

fn scheduled_upcoming_departures(
    tt: &Timetable,
    pattern: &PatternData,
    board_stop_idx: usize,
    selected_minute: i32,
    start_of_day_unix: i64,
    day_offset: Option<i32>,
    day_mask: u8,
) -> Vec<OutputUpcomingDeparture> {
    let mut minutes_set = BTreeSet::new();
    for entry in tt.stop_patterns_for(board_stop_idx) {
        let candidate = &tt.patterns[entry.pattern_idx as usize];
        if candidate.route_id != pattern.route_id || candidate.direction_id != pattern.direction_id {
            continue;
        }
        let pos = entry.stop_pos as usize;
        let (t_start, t_end) = tt.pattern_trip_range(entry.pattern_idx as usize);
        for trip in &tt.trips[t_start..t_end] {
            if !trip.runs_on(day_offset, day_mask) {
                continue;
            }
            if let Some(m) = tt.trip_dep_min(trip, pos) {
                let mi = i32::from(m);
                if mi >= selected_minute && mi <= selected_minute + 120 {
                    minutes_set.insert(mi);
                }
            }
        }
    }
    minutes_set.insert(selected_minute);

    minutes_set
        .into_iter()
        .take(5)
        .map(|m| OutputUpcomingDeparture {
            time_label: format_minutes_of_day(m),
            departure_unix: start_of_day_unix + i64::from(m) * 60,
            is_realtime: false,
            is_selected: m == selected_minute,
        })
        .collect()
}

fn reconstruct_option(
    ctx: &WindowContext<'_>,
    scratch: &RaptorScratch,
    final_label_id: i32,
    dest_stop_idx: u32,
    egress: EgressStop,
) -> Option<ScoredOption> {
    if final_label_id < 0 {
        return None;
    }
    let mut chain: Vec<Label> = Vec::with_capacity(6);
    let mut cur_id = final_label_id;
    let mut safety = 0;

    while cur_id >= 0 && safety < 16 {
        safety += 1;
        let lbl = scratch.arena[cur_id as usize];
        chain.push(lbl);
        cur_id = lbl.prev_label_id;
    }

    chain.reverse();
    if chain.is_empty() {
        return None;
    }

    // Defensive check against degenerate itineraries (same-route transfers, zero-hop legs, stop loops).
    let mut used_route_keys: HashSet<u32> = HashSet::with_capacity(4);
    let mut used_route_ids: HashSet<&str> = HashSet::with_capacity(4);
    let mut visited_stops: HashSet<u32> = HashSet::with_capacity(8);
    for (idx, lbl) in chain.iter().enumerate() {
        if lbl.is_walk {
            if idx == 0 {
                visited_stops.insert(lbl.stop_idx);
            } else if !visited_stops.insert(lbl.stop_idx) {
                return None;
            }
        } else if let Some(p_idx) = lbl.pattern_idx {
            let pattern = &ctx.tt.patterns[p_idx as usize];
            if !used_route_keys.insert(pattern.route_key_id)
                || !used_route_ids.insert(pattern.route_id.as_str())
            {
                return None;
            }
            let p_stops = ctx.tt.pattern_stop_slice(p_idx as usize);
            let board_stop_idx = p_stops[lbl.board_stop_pos as usize];
            if board_stop_idx == lbl.stop_idx || lbl.board_stop_pos >= lbl.alight_stop_pos {
                return None;
            }
            visited_stops.insert(board_stop_idx);
            if !visited_stops.insert(lbl.stop_idx) {
                return None;
            }
        }
    }

    let initial_walk_sec = if chain[0].is_walk {
        (chain[0].arrival_sec - chain[0].board_sec).max(0)
    } else {
        0
    };
    let first_transit_board_sec = chain
        .iter()
        .find(|l| !l.is_walk)
        .map_or(ctx.start_sec, |l| l.board_sec);
    let effective_start_sec = ctx.start_sec.max(first_transit_board_sec - initial_walk_sec);

    let mut legs: Vec<OutputLeg> = Vec::with_capacity(chain.len() + 1);
    let mut total_walk = 0.0;
    let mut has_deviation = false;
    let mut prev_sec = effective_start_sec;

    for (i, &lbl) in chain.iter().enumerate() {
        let stop = &ctx.tt.stops[lbl.stop_idx as usize];
        if lbl.is_walk {
            let prev_stop = if lbl.prev_label_id >= 0 {
                Some(&ctx.tt.stops[scratch.arena[lbl.prev_label_id as usize].stop_idx as usize])
            } else {
                None
            };
            let (from_lat, from_lon, from_label, from_out_stop) = if i == 0 {
                (ctx.req.origin_lat, ctx.req.origin_lon, ctx.req.origin_name.clone(), None)
            } else if let Some(ps) = prev_stop {
                (
                    ps.lat,
                    ps.lon,
                    ps.name.clone(),
                    Some(OutputStop {
                        id: ps.id.clone(),
                        code: ps.code.clone(),
                        name: ps.name.clone(),
                        lat: ps.lat,
                        lon: ps.lon,
                    }),
                )
            } else {
                (stop.lat, stop.lon, stop.name.clone(), None)
            };

            let walk_sec = (lbl.arrival_sec - lbl.board_sec).max(30);
            if lbl.walk_meters >= 20.0 {
                total_walk += lbl.walk_meters;
                legs.push(OutputLeg {
                    leg_type: "walk",
                    from_name: from_label,
                    to_name: stop.name.clone(),
                    from_stop: from_out_stop,
                    to_stop: Some(OutputStop {
                        id: stop.id.clone(),
                        code: stop.code.clone(),
                        name: stop.name.clone(),
                        lat: stop.lat,
                        lon: stop.lon,
                    }),
                    line: None,
                    alternative_lines: Vec::new(),
                    direction_id: None,
                    headsign: None,
                    points_lat: vec![from_lat, stop.lat],
                    points_lon: vec![from_lon, stop.lon],
                    distance_meters: lbl.walk_meters,
                    duration_seconds: walk_sec,
                    wait_seconds: 0,
                    scheduled_departure_unix: None,
                    scheduled_arrival_unix: None,
                    departure_time_label: None,
                    stop_count: 0,
                    is_realtime: false,
                    realtime_delay_seconds: None,
                    is_metro_static: false,
                    has_deviation: false,
                    deviation_summary: None,
                    upcoming_departures: Vec::new(),
                });
            }
            prev_sec = if i == 0 {
                effective_start_sec + walk_sec
            } else {
                lbl.arrival_sec
            };
        } else if let Some(p_idx) = lbl.pattern_idx {
            let pattern = &ctx.tt.patterns[p_idx as usize];
            let p_stops = ctx.tt.pattern_stop_slice(p_idx as usize);
            let board_stop_idx = p_stops[lbl.board_stop_pos as usize] as usize;
            let board_stop = &ctx.tt.stops[board_stop_idx];
            let alight_stop = stop;

            let dep_sec = lbl.board_sec;
            let arr_sec = lbl.arrival_sec;
            let wait_sec = (dep_sec - prev_sec).max(0);
            let ride_sec = (arr_sec - dep_sec).max(60);
            let total_leg_sec = wait_sec + ride_sec;

            let out_line = OutputLine {
                route_id: pattern.route_id.clone(),
                short_name: pattern.short_name.clone(),
                long_name: pattern.long_name.clone(),
                color_hex: pattern.color_hex.clone(),
                route_type: pattern.route_type,
                normalized_key: normalize_route_key(&pattern.short_name),
            };
            let (leg_dev, dev_reason) = ctx.dev.active_reason(&pattern.route_id);
            if leg_dev {
                has_deviation = true;
            }

            let dep_min = dep_sec / 60;
            let upcoming = scheduled_upcoming_departures(
                ctx.tt,
                pattern,
                board_stop_idx,
                dep_min,
                ctx.start_of_day_unix,
                ctx.day_offset,
                ctx.day_mask,
            );
            let dist = haversine_meters(board_stop.lat, board_stop.lon, alight_stop.lat, alight_stop.lon);

            legs.push(OutputLeg {
                leg_type: "transit",
                from_name: board_stop.name.clone(),
                to_name: alight_stop.name.clone(),
                from_stop: Some(OutputStop {
                    id: board_stop.id.clone(),
                    code: board_stop.code.clone(),
                    name: board_stop.name.clone(),
                    lat: board_stop.lat,
                    lon: board_stop.lon,
                }),
                to_stop: Some(OutputStop {
                    id: alight_stop.id.clone(),
                    code: alight_stop.code.clone(),
                    name: alight_stop.name.clone(),
                    lat: alight_stop.lat,
                    lon: alight_stop.lon,
                }),
                line: Some(out_line.clone()),
                alternative_lines: vec![out_line],
                direction_id: Some(pattern.direction_id),
                headsign: if pattern.headsign.is_empty() {
                    None
                } else {
                    Some(pattern.headsign.clone())
                },
                points_lat: vec![board_stop.lat, alight_stop.lat],
                points_lon: vec![board_stop.lon, alight_stop.lon],
                distance_meters: dist.max(100.0),
                duration_seconds: total_leg_sec,
                wait_seconds: wait_sec,
                scheduled_departure_unix: Some(ctx.start_of_day_unix + i64::from(dep_sec)),
                scheduled_arrival_unix: Some(ctx.start_of_day_unix + i64::from(arr_sec)),
                departure_time_label: Some(format_minutes_of_day(dep_min)),
                stop_count: i32::from(lbl.alight_stop_pos - lbl.board_stop_pos).max(1),
                is_realtime: lbl.is_realtime,
                realtime_delay_seconds: lbl.delay_sec,
                is_metro_static: pattern.is_metro,
                has_deviation: leg_dev,
                deviation_summary: dev_reason,
                upcoming_departures: upcoming,
            });
            prev_sec = arr_sec;
        }
    }

    let dest_stop = &ctx.tt.stops[dest_stop_idx as usize];
    let mut final_arr_sec = prev_sec;
    if egress.walk_meters >= 20.0 {
        total_walk += egress.walk_meters;
        let e_sec = egress.walk_sec.max(30);
        legs.push(OutputLeg {
            leg_type: "walk",
            from_name: dest_stop.name.clone(),
            to_name: ctx.req.dest_name.clone(),
            from_stop: Some(OutputStop {
                id: dest_stop.id.clone(),
                code: dest_stop.code.clone(),
                name: dest_stop.name.clone(),
                lat: dest_stop.lat,
                lon: dest_stop.lon,
            }),
            to_stop: None,
            line: None,
            alternative_lines: Vec::new(),
            direction_id: None,
            headsign: None,
            points_lat: vec![dest_stop.lat, ctx.req.dest_lat],
            points_lon: vec![dest_stop.lon, ctx.req.dest_lon],
            distance_meters: egress.walk_meters,
            duration_seconds: e_sec,
            wait_seconds: 0,
            scheduled_departure_unix: None,
            scheduled_arrival_unix: None,
            departure_time_label: None,
            stop_count: 0,
            is_realtime: false,
            realtime_delay_seconds: None,
            is_metro_static: false,
            has_deviation: false,
            deviation_summary: None,
            upcoming_departures: Vec::new(),
        });
        final_arr_sec += e_sec;
    } else if egress.walk_sec > 0 {
        final_arr_sec += egress.walk_sec;
    }

    let transit_count = legs.iter().filter(|l| l.leg_type == "transit").count();
    if transit_count == 0 {
        return None;
    }
    let transfers = (transit_count as i32 - 1).max(0);
    let total_sec = (final_arr_sec - effective_start_sec).max(60);
    let walk_weight = if ctx.req.prefer_less_walking {
        ctx.weights.walk_weight_prefer_less
    } else {
        ctx.weights.walk_weight_normal
    };
    let dev_penalty = if has_deviation {
        if ctx.req.avoid_deviations {
            ctx.weights.avoid_deviations_penalty_min
        } else {
            ctx.weights.deviation_base_penalty_min
        }
    } else {
        0.0
    };

    let live_penalty_min = if !ctx.rt.is_empty {
        let mut pen = 0.0;
        let mut seen_t = 0usize;
        for leg in &legs {
            if leg.leg_type != "transit" {
                continue;
            }
            seen_t += 1;
            if !leg.is_metro_static && !leg.is_realtime {
                pen += if seen_t == 1 { 6.0 } else { 3.0 };
            }
        }
        pen
    } else {
        0.0
    };

    let score = if ctx.req.time_mode == QueryTimeMode::ArriveBy {
        let early_buffer_min = f64::from((ctx.query_base_sec - final_arr_sec).max(0)) / 60.0;
        f64::from(total_sec) / 60.0
            + f64::from(transfers) * ctx.weights.transfer_penalty_min
            + total_walk / walk_weight
            + dev_penalty
            + live_penalty_min
            + early_buffer_min * ctx.weights.arrive_by_early_weight
    } else {
        let wait_from_query_min = f64::from((effective_start_sec - ctx.query_base_sec).max(0)) / 60.0;
        f64::from(total_sec) / 60.0
            + wait_from_query_min * ctx.weights.wait_from_query_weight
            + f64::from(transfers) * ctx.weights.transfer_penalty_min
            + total_walk / walk_weight
            + dev_penalty
            + live_penalty_min
    };

    let sig: String = legs
        .iter()
        .filter_map(|l| l.line.as_ref().map(|ln| ln.normalized_key.as_str()))
        .collect::<Vec<_>>()
        .join("-");

    Some(ScoredOption {
        option: OutputOption {
            id: format!("{sig}-{effective_start_sec}-{final_arr_sec}-{}", total_walk as i64),
            legs,
            total_duration_seconds: total_sec,
            total_walk_meters: total_walk,
            transfers,
            has_any_deviation: has_deviation,
            has_skipped_stop: false,
            score_minutes: score,
            departure_unix: ctx.start_of_day_unix + i64::from(effective_start_sec),
            arrival_unix: ctx.start_of_day_unix + i64::from(final_arr_sec),
        },
        arrival_sec: final_arr_sec,
    })
}

fn group_equivalent_options(items: Vec<ScoredOption>) -> Vec<ScoredOption> {
    let mut grouped: HashMap<String, ScoredOption> = HashMap::with_capacity(items.len());

    for item in items {
        let t_count = item.option.legs.iter().filter(|l| l.leg_type == "transit").count();
        if t_count == 0 {
            grouped.insert(item.option.id.clone(), item);
            continue;
        }
        let stop_chain: String = item
            .option
            .legs
            .iter()
            .filter(|l| l.leg_type == "transit")
            .map(|l| {
                format!(
                    "{}->{}",
                    l.from_stop.as_ref().map_or("", |s| s.id.as_str()),
                    l.to_stop.as_ref().map_or("", |s| s.id.as_str())
                )
            })
            .collect::<Vec<_>>()
            .join("|");
        let bucket = item.arrival_sec / 300;
        let key = format!("{stop_chain}@{bucket}");

        let Some(existing) = grouped.remove(&key) else {
            grouped.insert(key, item);
            continue;
        };

        let ex_t_count = existing.option.legs.iter().filter(|l| l.leg_type == "transit").count();
        if ex_t_count != t_count {
            let keep = if item.option.score_minutes < existing.option.score_minutes {
                item
            } else {
                existing
            };
            grouped.insert(key, keep);
            continue;
        }

        let (mut base, other) = if item.option.score_minutes < existing.option.score_minutes {
            (item, existing)
        } else {
            (existing, item)
        };

        let other_transit: Vec<&OutputLeg> = other
            .option
            .legs
            .iter()
            .filter(|l| l.leg_type == "transit")
            .collect();
        let mut other_idx = 0usize;
        for leg in &mut base.option.legs {
            if leg.leg_type != "transit" {
                continue;
            }
            if let Some(o_leg) = other_transit.get(other_idx) {
                for alt in &o_leg.alternative_lines {
                    if !leg.alternative_lines.iter().any(|a| a.normalized_key == alt.normalized_key) {
                        leg.alternative_lines.push(alt.clone());
                    }
                }
            }
            other_idx += 1;
        }
        grouped.insert(key, base);
    }

    grouped.into_values().collect()
}

pub fn deduplicate_and_sort(options: Vec<OutputOption>) -> Vec<OutputOption> {
    let mut best_by_sig: HashMap<String, OutputOption> = HashMap::with_capacity(options.len());
    for opt in options {
        let sig: String = {
            let parts: Vec<&str> = opt
                .legs
                .iter()
                .filter(|l| l.leg_type == "transit")
                .map(|l| l.line.as_ref().map_or("", |ln| ln.normalized_key.as_str()))
                .collect();
            if parts.is_empty() {
                "WALK_ONLY".to_string()
            } else {
                parts.join("→")
            }
        };
        if sig.is_empty() {
            continue;
        }
        match best_by_sig.get(&sig) {
            Some(existing) if opt.score_minutes >= existing.score_minutes => {}
            _ => {
                best_by_sig.insert(sig, opt);
            }
        }
    }

    let mut out: Vec<OutputOption> = best_by_sig.into_values().collect();
    out.sort_by(|a, b| {
        a.score_minutes
            .total_cmp(&b.score_minutes)
            .then_with(|| a.total_duration_seconds.cmp(&b.total_duration_seconds))
    });
    out
}

pub fn prune_dominated_options(options: Vec<OutputOption>) -> Vec<OutputOption> {
    let mut walk_only = Vec::new();
    let mut transit = Vec::new();
    for opt in options {
        if opt.legs.iter().any(|l| l.leg_type == "transit") {
            transit.push(opt);
        } else {
            walk_only.push(opt);
        }
    }
    if transit.len() <= 1 {
        walk_only.extend(transit);
        return walk_only;
    }

    let mut kept_transit: Vec<OutputOption> = Vec::with_capacity(transit.len());
    for (ci, cand) in transit.iter().enumerate() {
        let is_dominated = transit.iter().enumerate().any(|(oi, other)| {
            if oi == ci || other.id == cand.id || other.has_skipped_stop {
                return false;
            }
            if other.transfers < cand.transfers
                && other.total_duration_seconds <= cand.total_duration_seconds
                && other.total_walk_meters <= cand.total_walk_meters + 50.0
                && (!other.has_any_deviation || cand.has_any_deviation)
            {
                return true;
            }
            if other.transfers <= cand.transfers
                && other.total_duration_seconds <= cand.total_duration_seconds - 180
                && other.total_walk_meters <= cand.total_walk_meters + 100.0
                && (other.transfers < cand.transfers
                    || other.total_duration_seconds <= cand.total_duration_seconds - 480)
            {
                return true;
            }
            cand.transfers >= 2
                && other.transfers <= 1
                && other.total_duration_seconds <= cand.total_duration_seconds - 240
                && other.total_walk_meters <= cand.total_walk_meters + 250.0
        });
        if !is_dominated {
            kept_transit.push(cand.clone());
        }
    }

    if kept_transit.is_empty() {
        kept_transit.push(transit.into_iter().next().unwrap());
    }

    let mut combined = walk_only;
    combined.extend(kept_transit);
    combined.sort_by(|a, b| {
        a.score_minutes
            .total_cmp(&b.score_minutes)
            .then_with(|| a.total_duration_seconds.cmp(&b.total_duration_seconds))
    });
    combined
}

/// Extracts all scheduled GTFS departure runs at `req.stop_id` directly from the native CSR/SoA
/// `Timetable` without needing a duplicate Swift copy of `stops`/`patterns`/`trips`.
pub fn query_stop_departures(tt: &Timetable, req: &StopDeparturesRequest) -> Vec<OutputDepartureRun> {
    let Some(&board_stop_idx_u32) = tt.stop_id_to_idx.get(&req.stop_id) else {
        return Vec::new();
    };
    let board_stop_idx = board_stop_idx_u32 as usize;

    let norm_targets: HashSet<String> = req
        .short_names
        .iter()
        .map(|s| normalize_route_key(s))
        .collect();
    let route_targets: HashSet<&str> = req.route_ids.iter().map(String::as_str).collect();
    let skipped_set: HashSet<&str> = req.skipped_stop_ids.iter().map(String::as_str).collect();

    let mut collected: Vec<OutputDepartureRun> = Vec::new();

    for q in &req.queries {
        let min_bound = q.base_min - 2;
        let max_bound = q.base_min + 240;

        for entry in tt.stop_patterns_for(board_stop_idx) {
            let p_idx = entry.pattern_idx as usize;
            let pattern = &tt.patterns[p_idx];
            let matches_line = route_targets.contains(pattern.route_id.as_str())
                || norm_targets.contains(&normalize_route_key(&pattern.short_name));
            if !matches_line {
                continue;
            }
            if let Some(dir) = req.direction_id {
                if pattern.direction_id != dir {
                    continue;
                }
            }

            let board_pos = entry.stop_pos as usize;
            let p_stops = tt.pattern_stop_slice(p_idx);
            let stop_count = p_stops.len();
            let (t_start, t_end) = tt.pattern_trip_range(p_idx);

            for trip in &tt.trips[t_start..t_end] {
                if !trip.runs_on(q.day_offset, q.day_mask) {
                    continue;
                }
                let Some(dep_u16) = tt.trip_dep_min(trip, board_pos) else {
                    continue;
                };
                let dep_min = i32::from(dep_u16);
                if dep_min < min_bound || dep_min > max_bound {
                    continue;
                }

                let dep_unix = q.start_of_day_unix + i64::from(dep_min) * 60;
                let dep_label = format_minutes_of_day(dep_min);
                let mut stop_times = Vec::with_capacity(stop_count);

                for (pos, &raw_s) in p_stops.iter().enumerate() {
                    if raw_s == u32::MAX || (raw_s as usize) >= tt.stops.len() {
                        continue;
                    }
                    let s = &tt.stops[raw_s as usize];
                    let raw_min = if pos + 1 == stop_count {
                        tt.trip_arr_min(trip, pos)
                            .or_else(|| tt.trip_dep_min(trip, pos))
                            .map_or(dep_min, i32::from)
                    } else {
                        tt.trip_dep_min(trip, pos)
                            .or_else(|| tt.trip_arr_min(trip, pos))
                            .map_or(dep_min, i32::from)
                    };
                    stop_times.push(OutputDepartureStopTime {
                        stop: OutputStop {
                            id: s.id.clone(),
                            code: s.code.clone(),
                            name: s.name.clone(),
                            lat: s.lat,
                            lon: s.lon,
                        },
                        stop_index: pos as i32,
                        scheduled_unix: q.start_of_day_unix + i64::from(raw_min) * 60,
                        time_label: format_minutes_of_day(raw_min),
                        is_boarding_stop: pos == board_pos,
                        is_before_boarding: pos < board_pos,
                        is_skipped: skipped_set.contains(s.id.as_str()),
                    });
                }

                collected.push(OutputDepartureRun {
                    id: format!("{}-{}", trip.trip_id, dep_label),
                    departure_unix: dep_unix,
                    time_label: dep_label,
                    headsign: if pattern.headsign.is_empty() {
                        req.default_headsign.clone()
                    } else {
                        pattern.headsign.clone()
                    },
                    stops: stop_times,
                });
            }
        }
    }

    collected
}
