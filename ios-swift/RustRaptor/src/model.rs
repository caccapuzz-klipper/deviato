use serde::{Deserialize, Serialize};
use std::collections::HashMap;

pub const MAX_TRANSFERS: usize = 2;
pub const METRO_WALK_RADIUS_METERS: f64 = 1200.0;
pub const DEFAULT_WALK_RADIUS_METERS: f64 = 650.0;
pub const TRANSFER_WALK_RADIUS_METERS: f64 = 450.0;
pub const PREFER_LESS_WALK_RADIUS_METERS: f64 = 450.0;
pub const PREFER_LESS_METRO_RADIUS_METERS: f64 = 550.0;
pub const PREFER_LESS_TRANSFER_RADIUS_METERS: f64 = 250.0;
pub const WALKING_SPEED_MPS: f64 = 1.25;
pub const WALK_DETOUR_FACTOR: f64 = 1.25;
pub const METRO_ACCESS_PENALTY_SEC: i32 = 90;
pub const DEVIATION_BASE_PENALTY_MIN: f64 = 3.5;
pub const AVOID_DEVIATIONS_PENALTY_MIN: f64 = 12.0;
pub const MIN_TRANSFER_MINUTES: i32 = 2;

const EARTH_RADIUS_METERS: f64 = 6_371_000.0;

#[inline]
pub fn haversine_meters(lat1: f64, lon1: f64, lat2: f64, lon2: f64) -> f64 {
    let d_lat = (lat2 - lat1).to_radians();
    let d_lon = (lon2 - lon1).to_radians();
    let r_lat1 = lat1.to_radians();
    let r_lat2 = lat2.to_radians();

    let sin_d_lat = (d_lat * 0.5).sin();
    let sin_d_lon = (d_lon * 0.5).sin();
    let a = sin_d_lat * sin_d_lat + r_lat1.cos() * r_lat2.cos() * sin_d_lon * sin_d_lon;
    let c = 2.0 * a.sqrt().atan2((1.0 - a).max(0.0).sqrt());
    EARTH_RADIUS_METERS * c
}

/// Normalizes GTT route codes (`"3U"` -> `"3"`, `"72U"` -> `"72"`),
/// preserving codes like `"M1"`, `"10N"`, `"72B"`, `"72/"`.
pub fn normalize_route_key(raw: &str) -> String {
    let trimmed = raw.trim().to_ascii_uppercase();
    let bytes = trimmed.as_bytes();
    if bytes.len() >= 2 {
        let last = bytes[bytes.len() - 1];
        if last == b'U' || last == b'S' || last == b'E' {
            let prefix = &bytes[..bytes.len() - 1];
            if prefix.iter().all(|b| b.is_ascii_digit()) {
                return String::from_utf8_lossy(prefix).into_owned();
            }
        }
    }
    trimmed
}

#[inline]
pub fn format_minutes_of_day(total_minutes: i32) -> String {
    let wrapped = total_minutes.rem_euclid(1440);
    let h = wrapped / 60;
    let m = wrapped % 60;
    format!("{h:02}:{m:02}")
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Deserialize, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum QueryTimeMode {
    #[default]
    DepartNow,
    DepartAt,
    ArriveBy,
}

#[derive(Debug, Clone, Deserialize, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct RealtimeInput {
    #[serde(default)]
    pub trip_delays_sec: HashMap<String, i32>,
    #[serde(default)]
    pub stop_delays_by_trip: HashMap<String, HashMap<String, i32>>,
    #[serde(default)]
    pub stop_delays_by_sequence: HashMap<String, HashMap<String, i32>>,
    #[serde(default)]
    pub stop_times_by_sequence: HashMap<String, HashMap<String, i64>>,
    #[serde(default)]
    pub skipped_stops_by_trip: HashMap<String, Vec<String>>,
    #[serde(default)]
    pub cancelled_trip_ids: Vec<String>,
    #[serde(default)]
    pub stop_live_departures: HashMap<String, HashMap<String, Vec<i32>>>,
}

#[derive(Debug, Clone, Deserialize, Serialize, Default)]
#[serde(rename_all = "camelCase")]
pub struct DeviationsInput {
    #[serde(default)]
    pub active_routes: HashMap<String, Option<String>>,
    #[serde(default)]
    pub blocked_stops_by_route: HashMap<String, Vec<String>>,
}

#[derive(Debug, Clone, Copy, Deserialize, Serialize)]
#[serde(rename_all = "camelCase", default)]
pub struct RoutingWeights {
    pub transfer_penalty_min: f64,
    pub walk_weight_normal: f64,
    pub walk_weight_prefer_less: f64,
    pub wait_from_query_weight: f64,
    pub arrive_by_early_weight: f64,
    pub metro_access_penalty_sec: i32,
    pub min_transfer_minutes: i32,
    pub dest_slack_sec: i32,
    pub deviation_base_penalty_min: f64,
    pub avoid_deviations_penalty_min: f64,
    pub default_walk_radius_m: f64,
    pub metro_walk_radius_m: f64,
    pub transfer_walk_radius_m: f64,
}

impl Default for RoutingWeights {
    fn default() -> Self {
        Self {
            transfer_penalty_min: 4.0,
            walk_weight_normal: 140.0,
            walk_weight_prefer_less: 35.0,
            wait_from_query_weight: 0.45,
            arrive_by_early_weight: 0.35,
            metro_access_penalty_sec: METRO_ACCESS_PENALTY_SEC,
            min_transfer_minutes: MIN_TRANSFER_MINUTES,
            dest_slack_sec: 600,
            deviation_base_penalty_min: DEVIATION_BASE_PENALTY_MIN,
            avoid_deviations_penalty_min: AVOID_DEVIATIONS_PENALTY_MIN,
            default_walk_radius_m: DEFAULT_WALK_RADIUS_METERS,
            metro_walk_radius_m: METRO_WALK_RADIUS_METERS,
            transfer_walk_radius_m: TRANSFER_WALK_RADIUS_METERS,
        }
    }
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanRequest {
    pub origin_lat: f64,
    pub origin_lon: f64,
    pub origin_name: String,
    pub dest_lat: f64,
    pub dest_lon: f64,
    pub dest_name: String,
    pub query_sec: i32,
    pub start_of_day_unix: i64,
    pub day_mask: u8,
    pub day_offset: Option<i32>,
    pub yesterday_start_of_day_unix: Option<i64>,
    pub yesterday_day_mask: Option<u8>,
    pub yesterday_day_offset: Option<i32>,
    #[serde(default)]
    pub time_mode: QueryTimeMode,
    #[serde(default)]
    pub prefer_less_walking: bool,
    #[serde(default)]
    pub avoid_deviations: bool,
    #[serde(default = "default_max_transfers")]
    pub max_transfers: usize,
    pub realtime: Option<RealtimeInput>,
    pub deviations: Option<DeviationsInput>,
    #[serde(default)]
    pub weights: Option<RoutingWeights>,
}

fn default_max_transfers() -> usize {
    MAX_TRANSFERS
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct PlanResponse {
    pub options: Vec<OutputOption>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputOption {
    pub id: String,
    pub legs: Vec<OutputLeg>,
    pub total_duration_seconds: i32,
    pub total_walk_meters: f64,
    pub transfers: i32,
    pub has_any_deviation: bool,
    pub has_skipped_stop: bool,
    pub score_minutes: f64,
    pub departure_unix: i64,
    pub arrival_unix: i64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputLeg {
    #[serde(rename = "type")]
    pub leg_type: &'static str,
    pub from_name: String,
    pub to_name: String,
    pub from_stop: Option<OutputStop>,
    pub to_stop: Option<OutputStop>,
    pub line: Option<OutputLine>,
    pub alternative_lines: Vec<OutputLine>,
    pub direction_id: Option<i32>,
    pub headsign: Option<String>,
    pub points_lat: Vec<f64>,
    pub points_lon: Vec<f64>,
    pub distance_meters: f64,
    pub duration_seconds: i32,
    pub wait_seconds: i32,
    pub scheduled_departure_unix: Option<i64>,
    pub scheduled_arrival_unix: Option<i64>,
    pub departure_time_label: Option<String>,
    pub stop_count: i32,
    pub is_realtime: bool,
    pub realtime_delay_seconds: Option<i32>,
    pub is_metro_static: bool,
    pub has_deviation: bool,
    pub deviation_summary: Option<String>,
    pub upcoming_departures: Vec<OutputUpcomingDeparture>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputStop {
    pub id: String,
    pub code: Option<String>,
    pub name: String,
    pub lat: f64,
    pub lon: f64,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputLine {
    pub route_id: String,
    pub short_name: String,
    pub long_name: Option<String>,
    pub color_hex: Option<String>,
    pub route_type: Option<i32>,
    pub normalized_key: String,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputUpcomingDeparture {
    pub time_label: String,
    pub departure_unix: i64,
    pub is_realtime: bool,
    pub is_selected: bool,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StopDepartureDayQuery {
    pub start_of_day_unix: i64,
    pub day_mask: u8,
    pub day_offset: Option<i32>,
    pub base_min: i32,
}

#[derive(Debug, Clone, Deserialize, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StopDeparturesRequest {
    pub stop_id: String,
    pub route_ids: Vec<String>,
    pub short_names: Vec<String>,
    pub direction_id: Option<i32>,
    pub default_headsign: String,
    #[serde(default)]
    pub skipped_stop_ids: Vec<String>,
    pub queries: Vec<StopDepartureDayQuery>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StopDeparturesResponse {
    pub runs: Vec<OutputDepartureRun>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputDepartureRun {
    pub id: String,
    pub departure_unix: i64,
    pub time_label: String,
    pub headsign: String,
    pub stops: Vec<OutputDepartureStopTime>,
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OutputDepartureStopTime {
    pub stop: OutputStop,
    pub stop_index: i32,
    pub scheduled_unix: i64,
    pub time_label: String,
    pub is_boarding_stop: bool,
    pub is_before_boarding: bool,
    pub is_skipped: bool,
}
