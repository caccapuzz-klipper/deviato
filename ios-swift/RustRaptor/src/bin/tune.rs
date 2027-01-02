use deviato_raptor::model::{
    DeviationsInput, OutputOption, PlanRequest, QueryTimeMode, RoutingWeights,
};
use deviato_raptor::raptor::plan_trips;
use deviato_raptor::timetable::Timetable;
use serde::{Deserialize, Serialize};
use std::collections::{HashMap, HashSet};
use std::env;
use std::fs;
use std::io::{BufRead, BufReader, Read, Write};
use std::net::{TcpListener, TcpStream};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::thread;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

const SCENARIOS_JSON: &str = include_str!("../../tuner/scenarios.json");
const INDEX_HTML: &str = include_str!("../../tuner/index.html");

#[derive(Debug, Clone, Deserialize)]
#[serde(rename_all = "camelCase")]
struct Scenario {
    id: String,
    name: String,
    origin_lat: f64,
    origin_lon: f64,
    dest_lat: f64,
    dest_lon: f64,
    query_time: String,
    #[serde(default)]
    time_mode: QueryTimeMode,
    #[serde(default)]
    prefer_less_walking: bool,
    #[serde(default)]
    avoid_deviations: bool,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SnapshotEntry {
    id: String,
    name: String,
    query_ms: f64,
    top_signature: String,
    top_duration_min: i32,
    top_walk_m: i32,
    top_transfers: i32,
    top_score: f64,
    option_count: usize,
    all_signatures: Vec<String>,
    violations: Vec<String>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase")]
struct ApiPlanInput {
    origin_lat: f64,
    origin_lon: f64,
    dest_lat: f64,
    dest_lon: f64,
    query_sec: i32,
    #[serde(default)]
    date_ymd: Option<String>,
    #[serde(default)]
    day_mask: Option<u8>,
    #[serde(default)]
    time_mode: QueryTimeMode,
    #[serde(default)]
    prefer_less_walking: bool,
    #[serde(default)]
    avoid_deviations: bool,
    #[serde(default = "default_true")]
    use_deviations: bool,
    #[serde(default = "default_max_transfers")]
    max_transfers: usize,
    #[serde(default)]
    weights: Option<RoutingWeights>,
}

fn default_true() -> bool {
    true
}

fn default_max_transfers() -> usize {
    2
}

#[derive(Debug, Serialize)]
#[serde(rename_all = "camelCase")]
struct ApiPlanOutput {
    query_ms: f64,
    effective_date: String,
    effective_day_mask: u8,
    effective_day_offset: Option<i32>,
    deviations_active: usize,
    weights_used: RoutingWeights,
    options: Vec<OutputOption>,
}

#[derive(Debug, Deserialize)]
struct RawDeviationsFile {
    #[serde(default)]
    linee: HashMap<String, RawDevLine>,
}

#[derive(Debug, Deserialize)]
struct RawDevLine {
    #[serde(default)]
    r: Option<String>,
    #[serde(default)]
    dev: bool,
    #[serde(default)]
    sosp: Vec<String>,
    #[serde(default)]
    motivo: Option<String>,
}

// MARK: - Pure-Rust Europe/Rome calendar & DST helpers

fn days_from_civil(y: i64, m: i64, d: i64) -> i64 {
    let y = y - if m <= 2 { 1 } else { 0 };
    let era = y.div_euclid(400);
    let yoe = y.rem_euclid(400);
    let doy = (153 * (m + if m > 2 { -3 } else { 9 }) + 2) / 5 + d - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    era * 146_097 + doe - 719_468
}

fn civil_from_days(z: i64) -> (i32, u32, u32) {
    let z = z + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z.rem_euclid(146_097);
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let y = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let d = doy - (153 * mp + 2) / 5 + 1;
    let m = mp + if mp < 10 { 3 } else { -9 };
    let y = y + if m <= 2 { 1 } else { 0 };
    (y as i32, m as u32, d as u32)
}

fn last_sunday_day(y: i32, month: u32) -> u32 {
    let d31_days = days_from_civil(i64::from(y), i64::from(month), 31);
    let wd_from_sun = (d31_days + 4).rem_euclid(7);
    31 - (wd_from_sun as u32)
}

fn eu_dst_bounds_utc(y: i32) -> (i64, i64) {
    let mar_sun = last_sunday_day(y, 3);
    let oct_sun = last_sunday_day(y, 10);
    let start = days_from_civil(i64::from(y), 3, i64::from(mar_sun)) * 86_400 + 3600;
    let end = days_from_civil(i64::from(y), 10, i64::from(oct_sun)) * 86_400 + 3600;
    (start, end)
}

fn rome_day_start_unix(y: i32, m: u32, d: u32) -> i64 {
    let days = days_from_civil(i64::from(y), i64::from(m), i64::from(d));
    let utc_cet = days * 86_400 - 3600;
    let (dst_start, dst_end) = eu_dst_bounds_utc(y);
    let offset = if utc_cet >= dst_start && utc_cet < dst_end {
        7200
    } else {
        3600
    };
    days * 86_400 - offset
}

fn weekday_mask(y: i32, m: u32, d: u32) -> u8 {
    let days = days_from_civil(i64::from(y), i64::from(m), i64::from(d));
    match (days + 3).rem_euclid(7) {
        0..=4 => 1, // Mon-Fri
        5 => 2,     // Saturday
        _ => 4,     // Sunday / Holiday
    }
}

fn parse_ymd(s: &str) -> Option<(i32, u32, u32)> {
    let mut parts = s.trim().split('-');
    let y: i32 = parts.next()?.parse().ok()?;
    let m: u32 = parts.next()?.parse().ok()?;
    let d: u32 = parts.next()?.parse().ok()?;
    if !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    Some((y, m, d))
}

fn compute_day_offset(cal_start: Option<&str>, y: i32, m: u32, d: u32) -> Option<i32> {
    let (cy, cm, cd) = parse_ymd(cal_start?)?;
    let target_days = days_from_civil(i64::from(y), i64::from(m), i64::from(d));
    let cal_days = days_from_civil(i64::from(cy), i64::from(cm), i64::from(cd));
    let diff = target_days - cal_days;
    if (0..14).contains(&diff) {
        Some(diff as i32)
    } else {
        None
    }
}

fn current_rome_date_time() -> (i32, u32, u32, i32, u8) {
    let now_utc = SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |d| d.as_secs() as i64);
    let (approx_y, _, _) = civil_from_days(now_utc.div_euclid(86_400));
    let (dst_start, dst_end) = eu_dst_bounds_utc(approx_y);
    let offset = if now_utc >= dst_start && now_utc < dst_end {
        7200
    } else {
        3600
    };
    let rome_sec = now_utc + offset;
    let days = rome_sec.div_euclid(86_400);
    let sec_of_day = rome_sec.rem_euclid(86_400) as i32;
    let (y, m, d) = civil_from_days(days);
    let mask = weekday_mask(y, m, d);
    (y, m, d, sec_of_day, mask)
}

fn format_ymd(y: i32, m: u32, d: u32) -> String {
    format!("{y:04}-{m:02}-{d:02}")
}

fn format_hhmm_from_sec(sec: i32) -> String {
    let clamped = sec.rem_euclid(86_400);
    let h = clamped / 3600;
    let m = (clamped % 3600) / 60;
    format!("{h:02}:{m:02}")
}

fn parse_hhmm_sec(hhmm: &str) -> i32 {
    let mut parts = hhmm.split(':');
    let h: i32 = parts.next().and_then(|s| s.parse().ok()).unwrap_or(8);
    let m: i32 = parts.next().and_then(|s| s.parse().ok()).unwrap_or(0);
    (h * 60 + m) * 60
}

fn option_signature(opt: &OutputOption) -> String {
    let parts: Vec<String> = opt
        .legs
        .iter()
        .filter(|l| l.leg_type == "transit")
        .filter_map(|l| l.line.as_ref().map(|ln| ln.short_name.clone()))
        .collect();
    if parts.is_empty() {
        "WALK".to_string()
    } else {
        parts.join("->")
    }
}

fn check_invariants(scenario_id: &str, options: &[OutputOption]) -> Vec<String> {
    let mut errors = Vec::new();
    for (idx, opt) in options.iter().enumerate() {
        let mut seen_keys = HashSet::new();
        let mut seen_route_ids = HashSet::new();
        let mut prev_was_walk = false;

        for leg in &opt.legs {
            let is_walk = leg.leg_type == "walk";
            if is_walk && prev_was_walk {
                errors.push(format!("{scenario_id}#{idx}: consecutive walk legs"));
            }
            prev_was_walk = is_walk;

            if !is_walk {
                if leg.stop_count < 1 {
                    errors.push(format!("{scenario_id}#{idx}: zero-stop transit leg"));
                }
                if let (Some(f), Some(t)) = (&leg.from_stop, &leg.to_stop) {
                    if f.id == t.id {
                        errors.push(format!("{scenario_id}#{idx}: same board/alight stop {}", f.id));
                    }
                }
                if let Some(line) = &leg.line {
                    if !seen_keys.insert(line.normalized_key.as_str())
                        || !seen_route_ids.insert(line.route_id.as_str())
                    {
                        errors.push(format!(
                            "{scenario_id}#{idx}: repeated line {} ({})",
                            line.short_name,
                            option_signature(opt)
                        ));
                    }
                }
            }
        }
    }
    errors
}

fn resolve_orari_path(cli_path: Option<String>) -> PathBuf {
    if let Some(p) = cli_path {
        return PathBuf::from(p);
    }
    if let Ok(env_p) = env::var("DEVIATO_ORARI") {
        return PathBuf::from(env_p);
    }
    env::temp_dir().join("orari.bin.gz")
}

fn resolve_deviations_path(cli_path: Option<String>) -> Option<PathBuf> {
    if let Some(p) = cli_path {
        return Some(PathBuf::from(p));
    }
    if let Ok(env_p) = env::var("DEVIATO_DEVIATIONS") {
        return Some(PathBuf::from(env_p));
    }
    let default_temp = env::temp_dir().join("deviazioni_attive.json");
    if default_temp.exists() {
        Some(default_temp)
    } else {
        None
    }
}

fn load_timetable(path: &Path) -> Timetable {
    let bytes = fs::read(path).unwrap_or_else(|e| {
        panic!("Cannot read {}: {e}. Pass --orari <path> or set DEVIATO_ORARI.", path.display())
    });
    let t0 = Instant::now();
    let tt = Timetable::from_bytes(&bytes).expect("Failed to parse orari.bin.gz");
    eprintln!(
        "Loaded {} (stops={}, patterns={}, trips={}, calStart={:?}) in {:.1} ms",
        path.display(),
        tt.stops.len(),
        tt.patterns.len(),
        tt.trips.len(),
        tt.calendar_start_ymd,
        t0.elapsed().as_secs_f64() * 1000.0
    );
    tt
}

fn load_deviations(path: Option<&Path>) -> Option<DeviationsInput> {
    let p = path?;
    let raw = fs::read_to_string(p).ok()?;
    let parsed: RawDeviationsFile = serde_json::from_str(&raw).ok()?;
    let mut active_routes = HashMap::new();
    let mut blocked_stops_by_route = HashMap::new();
    for (key, entry) in parsed.linee {
        let rid = entry.r.unwrap_or(key);
        if entry.dev {
            active_routes.insert(rid.clone(), entry.motivo);
        }
        if !entry.sosp.is_empty() {
            blocked_stops_by_route.insert(rid, entry.sosp);
        }
    }
    eprintln!(
        "Loaded {} ({} deviated lines)",
        p.display(),
        active_routes.len()
    );
    Some(DeviationsInput {
        active_routes,
        blocked_stops_by_route,
    })
}

#[allow(clippy::too_many_arguments)]
fn build_plan_request(
    tt: &Timetable,
    origin_lat: f64,
    origin_lon: f64,
    dest_lat: f64,
    dest_lon: f64,
    query_sec: i32,
    date_ymd: Option<&str>,
    override_day_mask: Option<u8>,
    time_mode: QueryTimeMode,
    prefer_less_walking: bool,
    avoid_deviations: bool,
    max_transfers: usize,
    deviations: Option<DeviationsInput>,
    weights: Option<RoutingWeights>,
) -> (PlanRequest, String, u8, Option<i32>) {
    let (now_y, now_m, now_d, _, _) = current_rome_date_time();
    let (y, m, d) = date_ymd.and_then(parse_ymd).unwrap_or((now_y, now_m, now_d));

    let cal_start = tt.calendar_start_ymd.as_deref();
    let day_mask = override_day_mask.unwrap_or_else(|| weekday_mask(y, m, d));
    let day_offset = compute_day_offset(cal_start, y, m, d);
    let start_of_day_unix = rome_day_start_unix(y, m, d);

    let yest_days = days_from_civil(i64::from(y), i64::from(m), i64::from(d)) - 1;
    let (yy, ym, yd) = civil_from_days(yest_days);
    let yest_start_unix = rome_day_start_unix(yy, ym, yd);
    let yest_mask = weekday_mask(yy, ym, yd);
    let yest_offset = compute_day_offset(cal_start, yy, ym, yd);

    let req = PlanRequest {
        origin_lat,
        origin_lon,
        origin_name: "Origine".into(),
        dest_lat,
        dest_lon,
        dest_name: "Destinazione".into(),
        query_sec,
        start_of_day_unix,
        day_mask,
        day_offset,
        yesterday_start_of_day_unix: Some(yest_start_unix),
        yesterday_day_mask: Some(yest_mask),
        yesterday_day_offset: yest_offset,
        time_mode,
        prefer_less_walking,
        avoid_deviations,
        max_transfers,
        realtime: None,
        deviations,
        weights,
    };

    (req, format_ymd(y, m, d), day_mask, day_offset)
}

fn run_bench(args: &[String]) {
    let mut orari_arg = None;
    let mut dev_arg = None;
    let mut weights_arg = None;
    let mut save_arg = None;
    let mut diff_arg = None;
    let mut use_now = false;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--orari" if i + 1 < args.len() => {
                orari_arg = Some(args[i + 1].clone());
                i += 2;
            }
            "--deviations" if i + 1 < args.len() => {
                dev_arg = Some(args[i + 1].clone());
                i += 2;
            }
            "--weights" if i + 1 < args.len() => {
                weights_arg = Some(args[i + 1].clone());
                i += 2;
            }
            "--save" if i + 1 < args.len() => {
                save_arg = Some(args[i + 1].clone());
                i += 2;
            }
            "--diff" if i + 1 < args.len() => {
                diff_arg = Some(args[i + 1].clone());
                i += 2;
            }
            "--now" => {
                use_now = true;
                i += 1;
            }
            other => {
                eprintln!("Unknown bench flag: {other}");
                std::process::exit(2);
            }
        }
    }

    let weights: Option<RoutingWeights> = weights_arg.as_ref().map(|p| {
        let raw = fs::read_to_string(p).expect("Failed to read --weights file");
        serde_json::from_str(&raw).expect("Invalid RoutingWeights JSON")
    });

    let tt = load_timetable(&resolve_orari_path(orari_arg));
    let deviations = load_deviations(resolve_deviations_path(dev_arg).as_deref());
    let (now_y, now_m, now_d, now_sec, now_mask) = current_rome_date_time();
    let today_ymd = format_ymd(now_y, now_m, now_d);
    let today_offset = compute_day_offset(tt.calendar_start_ymd.as_deref(), now_y, now_m, now_d);
    eprintln!(
        "Calendar: date={today_ymd}, time={}, dayMask={now_mask}, dayOffset={today_offset:?}",
        format_hhmm_from_sec(now_sec)
    );

    let scenarios: Vec<Scenario> =
        serde_json::from_str(SCENARIOS_JSON).expect("Invalid embedded scenarios.json");

    let mut entries = Vec::with_capacity(scenarios.len());
    let mut total_violations = 0usize;

    println!(
        "\n{:<36} | {:>6} | {:>4} | {:>5} | {:>5} | {:>6} | Top Route",
        "Scenario", "ms", "Opts", "Dur", "Walk", "Score"
    );
    println!("{}", "-".repeat(100));

    for sc in &scenarios {
        let q_sec = if use_now {
            now_sec
        } else {
            parse_hhmm_sec(&sc.query_time)
        };
        let (req, _, _, _) = build_plan_request(
            &tt,
            sc.origin_lat,
            sc.origin_lon,
            sc.dest_lat,
            sc.dest_lon,
            q_sec,
            Some(&today_ymd),
            None,
            sc.time_mode,
            sc.prefer_less_walking,
            sc.avoid_deviations,
            2,
            deviations.clone(),
            weights,
        );
        let t0 = Instant::now();
        let opts = plan_trips(&tt, &req);
        let query_ms = t0.elapsed().as_secs_f64() * 1000.0;
        let violations = check_invariants(&sc.id, &opts);
        total_violations += violations.len();

        let (top_sig, top_dur, top_walk, top_xf, top_score) = if let Some(top) = opts.first() {
            (
                option_signature(top),
                top.total_duration_seconds / 60,
                top.total_walk_meters.round() as i32,
                top.transfers,
                top.score_minutes,
            )
        } else {
            ("NONE".into(), 0, 0, 0, 0.0)
        };

        println!(
            "{:<36} | {:>6.1} | {:>4} | {:>3}m | {:>4}m | {:>6.1} | {}",
            sc.id,
            query_ms,
            opts.len(),
            top_dur,
            top_walk,
            top_score,
            top_sig
        );
        for v in &violations {
            eprintln!("  VIOLATION: {v}");
        }

        entries.push(SnapshotEntry {
            id: sc.id.clone(),
            name: sc.name.clone(),
            query_ms,
            top_signature: top_sig,
            top_duration_min: top_dur,
            top_walk_m: top_walk,
            top_transfers: top_xf,
            top_score,
            option_count: opts.len(),
            all_signatures: opts.iter().take(5).map(option_signature).collect(),
            violations,
        });
    }

    if let Some(baseline_path) = diff_arg {
        let raw = fs::read_to_string(&baseline_path).expect("Failed to read --diff file");
        let base: Vec<SnapshotEntry> = serde_json::from_str(&raw).expect("Invalid diff JSON");
        let by_id: HashMap<&str, &SnapshotEntry> = base.iter().map(|e| (e.id.as_str(), e)).collect();
        println!("\n=== Diff vs {baseline_path} ===");
        let mut diffs = 0usize;
        for cur in &entries {
            if let Some(old) = by_id.get(cur.id.as_str()) {
                let changed = old.top_signature != cur.top_signature
                    || old.top_duration_min != cur.top_duration_min
                    || (old.top_walk_m - cur.top_walk_m).abs() >= 20
                    || (old.top_score - cur.top_score).abs() >= 0.2;
                if changed {
                    diffs += 1;
                    println!(
                        "  {}: {} ({}m, {}m walk, {:.1}) -> {} ({}m, {}m walk, {:.1})",
                        cur.id,
                        old.top_signature,
                        old.top_duration_min,
                        old.top_walk_m,
                        old.top_score,
                        cur.top_signature,
                        cur.top_duration_min,
                        cur.top_walk_m,
                        cur.top_score,
                    );
                }
            }
        }
        if diffs == 0 {
            println!("  No top-route changes vs baseline.");
        }
    }

    if let Some(save_path) = save_arg {
        let json = serde_json::to_string_pretty(&entries).unwrap();
        fs::write(&save_path, json).expect("Failed to write --save file");
        println!("\nSaved snapshot to {save_path}");
    }

    println!("\nSummary: {} scenarios, {total_violations} invariant violations.", entries.len());
    if total_violations > 0 {
        std::process::exit(1);
    }
}

fn write_http_response(stream: &mut TcpStream, status: &str, content_type: &str, body: &[u8]) {
    let header = format!(
        "HTTP/1.1 {status}\r\nContent-Type: {content_type}\r\nContent-Length: {}\r\nConnection: close\r\nAccess-Control-Allow-Origin: *\r\n\r\n",
        body.len()
    );
    let _ = stream.write_all(header.as_bytes());
    let _ = stream.write_all(body);
    let _ = stream.flush();
}

fn handle_client(mut stream: TcpStream, tt: &Timetable, deviations: Option<&DeviationsInput>) {
    let mut reader = BufReader::new(stream.try_clone().expect("clone TcpStream"));
    let mut request_line = String::new();
    if reader.read_line(&mut request_line).unwrap_or(0) == 0 {
        return;
    }
    let mut parts = request_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let path = parts.next().unwrap_or("/");

    let mut content_length = 0usize;
    loop {
        let mut line = String::new();
        if reader.read_line(&mut line).unwrap_or(0) == 0 {
            break;
        }
        let trimmed = line.trim();
        if trimmed.is_empty() {
            break;
        }
        if let Some((k, v)) = trimmed.split_once(':') {
            if k.eq_ignore_ascii_case("Content-Length") {
                content_length = v.trim().parse().unwrap_or(0);
            }
        }
    }

    let mut body = vec![0u8; content_length.min(1024 * 1024)];
    if !body.is_empty() && reader.read_exact(&mut body).is_err() {
        write_http_response(&mut stream, "400 Bad Request", "text/plain", b"truncated body");
        return;
    }

    match (method, path) {
        ("GET", "/") => {
            write_http_response(&mut stream, "200 OK", "text/html; charset=utf-8", INDEX_HTML.as_bytes());
        }
        ("GET", "/api/scenarios") => {
            write_http_response(&mut stream, "200 OK", "application/json", SCENARIOS_JSON.as_bytes());
        }
        ("GET", "/api/health") => {
            let (y, m, d, sec, mask) = current_rome_date_time();
            let ymd = format_ymd(y, m, d);
            let now_hhmm = format_hhmm_from_sec(sec);
            let day_off = compute_day_offset(tt.calendar_start_ymd.as_deref(), y, m, d);
            let dev_count = deviations.map_or(0, |dv| dv.active_routes.len());
            let cal_json = tt
                .calendar_start_ymd
                .as_deref()
                .map_or_else(|| "null".to_string(), |s| format!("\"{s}\""));
            let off_json = day_off.map_or_else(|| "null".to_string(), |v| v.to_string());
            let payload = format!(
                "{{\"ok\":true,\"stops\":{},\"patterns\":{},\"trips\":{},\"calStart\":{cal_json},\"todayYmd\":\"{ymd}\",\"nowTime\":\"{now_hhmm}\",\"todayDayMask\":{mask},\"todayDayOffset\":{off_json},\"deviationsCount\":{dev_count}}}",
                tt.stops.len(),
                tt.patterns.len(),
                tt.trips.len()
            );
            write_http_response(&mut stream, "200 OK", "application/json", payload.as_bytes());
        }
        ("POST", "/api/plan") => match serde_json::from_slice::<ApiPlanInput>(&body) {
            Ok(input) => {
                let weights_used = input.weights.unwrap_or_default();
                let active_devs = if input.use_deviations {
                    deviations.cloned()
                } else {
                    None
                };
                let deviations_active = active_devs.as_ref().map_or(0, |d| d.active_routes.len());
                let (req, effective_date, effective_day_mask, effective_day_offset) =
                    build_plan_request(
                        tt,
                        input.origin_lat,
                        input.origin_lon,
                        input.dest_lat,
                        input.dest_lon,
                        input.query_sec,
                        input.date_ymd.as_deref(),
                        input.day_mask,
                        input.time_mode,
                        input.prefer_less_walking,
                        input.avoid_deviations,
                        input.max_transfers,
                        active_devs,
                        Some(weights_used),
                    );
                let t0 = Instant::now();
                let options = plan_trips(tt, &req);
                let query_ms = t0.elapsed().as_secs_f64() * 1000.0;
                let resp = ApiPlanOutput {
                    query_ms,
                    effective_date,
                    effective_day_mask,
                    effective_day_offset,
                    deviations_active,
                    weights_used,
                    options,
                };
                let json = serde_json::to_vec(&resp).unwrap();
                write_http_response(&mut stream, "200 OK", "application/json", &json);
            }
            Err(e) => {
                let msg = format!("{{\"error\":\"{}\"}}", e.to_string().replace('"', "'"));
                write_http_response(&mut stream, "400 Bad Request", "application/json", msg.as_bytes());
            }
        },
        _ => {
            write_http_response(&mut stream, "404 Not Found", "text/plain", b"not found");
        }
    }
}

fn run_serve(args: &[String]) {
    let mut port: u16 = 8787;
    let mut orari_arg = None;
    let mut dev_arg = None;

    let mut i = 0;
    while i < args.len() {
        match args[i].as_str() {
            "--port" if i + 1 < args.len() => {
                port = args[i + 1].parse().expect("Invalid --port");
                i += 2;
            }
            "--orari" if i + 1 < args.len() => {
                orari_arg = Some(args[i + 1].clone());
                i += 2;
            }
            "--deviations" if i + 1 < args.len() => {
                dev_arg = Some(args[i + 1].clone());
                i += 2;
            }
            other => {
                eprintln!("Unknown serve flag: {other}");
                std::process::exit(2);
            }
        }
    }

    let tt = Arc::new(load_timetable(&resolve_orari_path(orari_arg)));
    let devs = Arc::new(load_deviations(resolve_deviations_path(dev_arg).as_deref()));
    let listener = TcpListener::bind(("127.0.0.1", port)).expect("Failed to bind port");
    println!("DeviaTo RAPTOR Tuner active at http://127.0.0.1:{port}");

    for stream in listener.incoming().flatten() {
        let tt_ref = Arc::clone(&tt);
        let dev_ref = Arc::clone(&devs);
        thread::spawn(move || handle_client(stream, &tt_ref, dev_ref.as_ref().as_ref()));
    }
}

fn main() {
    let args: Vec<String> = env::args().skip(1).collect();
    match args.first().map(String::as_str) {
        Some("bench") => run_bench(&args[1..]),
        Some("serve") => run_serve(&args[1..]),
        _ => {
            eprintln!("Usage:\n  tune bench [--orari <path>] [--deviations <path>] [--weights <path>] [--save <path>] [--diff <baseline.json>] [--now]\n  tune serve [--port 8787] [--orari <path>] [--deviations <path>]");
            std::process::exit(2);
        }
    }
}
