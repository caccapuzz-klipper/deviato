pub mod ffi;
pub mod model;
pub mod raptor;
pub mod timetable;

#[cfg(test)]
mod tests {
    use crate::ffi::{
        deviato_raptor_calendar_start, deviato_raptor_free_bytes, deviato_raptor_free_timetable,
        deviato_raptor_load_timetable, deviato_raptor_plan, deviato_raptor_stop_departures,
        deviato_raptor_version,
    };
    use crate::model::{
        DeviationsInput, PlanRequest, QueryTimeMode, RealtimeInput, StopDepartureDayQuery,
        StopDeparturesRequest, StopDeparturesResponse,
    };
    use crate::raptor::plan_trips;
    use crate::timetable::Timetable;
    use flate2::write::GzEncoder;
    use flate2::Compression;
    use std::collections::HashMap;
    use std::ffi::CStr;
    use std::io::Write;

    fn base_request(query_sec: i32, day_mask: u8, day_offset: Option<i32>) -> PlanRequest {
        PlanRequest {
            origin_lat: 45.080,
            origin_lon: 7.660,
            origin_name: "Origine".to_string(),
            dest_lat: 45.050,
            dest_lon: 7.660,
            dest_name: "Destinazione".to_string(),
            query_sec,
            start_of_day_unix: 1_767_222_000,
            day_mask,
            day_offset,
            yesterday_start_of_day_unix: None,
            yesterday_day_mask: None,
            yesterday_day_offset: None,
            time_mode: QueryTimeMode::DepartNow,
            prefer_less_walking: false,
            avoid_deviations: false,
            max_transfers: 2,
            realtime: None,
            deviations: None,
            weights: None,
        }
    }

    #[test]
    fn test_gzip_load_and_14day_bitmask() {
        let json = r#"{
          "v": 1,
          "calStart": "2026-12-29",
          "stops": [
            ["S0", "1", "Start", 45.080, 7.660, 0],
            ["S1", "2", "End", 45.050, 7.660, 0]
          ],
          "patterns": [{
            "id": "p68",
            "r": "68U",
            "sn": "68",
            "d": 0,
            "h": "End",
            "s": [0, 1],
            "t": [["t_only_jan1", 1, 485, [0, 10], [0, 10], 8]]
          }],
          "footpaths": [[], []]
        }"#;

        let mut enc = GzEncoder::new(Vec::new(), Compression::default());
        enc.write_all(json.as_bytes()).unwrap();
        let gz = enc.finish().unwrap();

        let tt = Timetable::from_bytes(&gz).expect("must decode gzip timetable");
        assert_eq!(tt.stops.len(), 2);
        assert_eq!(tt.trips.len(), 1);

        // Day offset 1 (Dec 30): bit 3 (8) is NOT set -> must not run despite weekday mask 1.
        let req_dec30 = base_request(8 * 3600, 1, Some(1));
        assert!(plan_trips(&tt, &req_dec30).is_empty());

        // Day offset 3 (Jan 1): bit 3 (8) IS set -> must run.
        let req_jan1 = base_request(8 * 3600, 1, Some(3));
        let res = plan_trips(&tt, &req_jan1);
        assert_eq!(res.len(), 1);
        assert_eq!(
            res[0].legs.iter().find(|l| l.leg_type == "transit").unwrap().departure_time_label.as_deref(),
            Some("08:05")
        );
    }

    #[test]
    fn test_realtime_delay_cancel_and_metro_exclusion() {
        let json = r#"{
          "stops": [
            ["S0", "1", "Start", 45.070, 7.680, 0],
            ["S1", "2", "End", 45.050, 7.680, 0],
            ["M0", "M1", "MetroA", 45.070, 7.680, 1],
            ["M1", "M2", "MetroB", 45.050, 7.680, 1]
          ],
          "patterns": [
            {
              "r": "15U", "sn": "15", "d": 0, "h": "End", "s": [0, 1],
              "t": [
                ["t_cancel", 7, 485, [0, 10], [0, 10]],
                ["t_delay", 7, 490, [0, 10], [0, 10]]
              ]
            },
            {
              "r": "METROU", "sn": "M1", "rt": 1, "d": 0, "h": "Bengasi", "s": [2, 3],
              "t": [["m_static", 7, 492, [0, 6], [0, 6]]]
            }
          ],
          "footpaths": [[], [], [], []]
        }"#;

        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();
        let mut delays = HashMap::new();
        delays.insert("t_delay".to_string(), 180);
        delays.insert("m_static".to_string(), 600); // Must be ignored for Metro!

        let mut req = base_request(8 * 3600, 1, None);
        req.origin_lat = 45.070;
        req.origin_lon = 7.680;
        req.dest_lat = 45.050;
        req.dest_lon = 7.680;
        req.realtime = Some(RealtimeInput {
            trip_delays_sec: delays,
            cancelled_trip_ids: vec!["t_cancel".to_string(), "m_static".to_string()],
            ..Default::default()
        });

        let res = plan_trips(&tt, &req);
        let bus = res.iter().find(|o| {
            o.legs.iter().any(|l| l.line.as_ref().is_some_and(|ln| ln.short_name == "15"))
        });
        let bus_leg = bus.unwrap().legs.iter().find(|l| l.leg_type == "transit").unwrap();
        assert_eq!(bus_leg.departure_time_label.as_deref(), Some("08:13"));
        assert!(bus_leg.is_realtime);

        let metro = res.iter().find(|o| {
            o.legs.iter().any(|l| l.line.as_ref().is_some_and(|ln| ln.short_name == "M1"))
        });
        let metro_leg = metro.unwrap().legs.iter().find(|l| l.leg_type == "transit").unwrap();
        assert_eq!(metro_leg.departure_time_label.as_deref(), Some("08:12"));
        assert!(metro_leg.is_metro_static);
        assert!(!metro_leg.is_realtime);
    }

    #[test]
    fn test_corridor_grouping_and_avoid_deviations() {
        let json = r#"{
          "stops": [
            ["C0", "1", "Start", 45.080, 7.660, 0],
            ["C1", "2", "End", 45.050, 7.660, 0],
            ["C2", "3", "StartAlt", 45.0804, 7.6604, 0]
          ],
          "patterns": [
            {"r": "59U", "sn": "59", "d": 0, "h": "End", "s": [0, 1], "t": [["t59", 7, 485, [0, 10], [0, 10]]]},
            {"r": "59BU", "sn": "59/", "d": 0, "h": "End", "s": [0, 1], "t": [["t59b", 7, 486, [0, 10], [0, 10]]]},
            {"r": "11U", "sn": "11", "d": 0, "h": "End", "s": [2, 1], "t": [["t11", 7, 485, [0, 14], [0, 14]]]}
          ],
          "footpaths": [[], [], []]
        }"#;
        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();
        let mut active_routes = HashMap::new();
        active_routes.insert("59U".to_string(), Some("Lavori".to_string()));
        active_routes.insert("59BU".to_string(), Some("Lavori".to_string()));

        let mut req = base_request(8 * 3600, 1, None);
        req.avoid_deviations = true;
        req.deviations = Some(DeviationsInput {
            active_routes,
            blocked_stops_by_route: HashMap::new(),
        });

        let res = plan_trips(&tt, &req);
        assert_eq!(
            res[0].legs.iter().find(|l| l.leg_type == "transit").unwrap().line.as_ref().unwrap().short_name,
            "11"
        );
        let corridor = res
            .iter()
            .find(|o| o.legs.iter().any(|l| l.line.as_ref().is_some_and(|ln| ln.short_name == "59" || ln.short_name == "59/")))
            .unwrap();
        let c_leg = corridor.legs.iter().find(|l| l.leg_type == "transit").unwrap();
        assert_eq!(c_leg.alternative_lines.len(), 2);
    }

    #[test]
    fn test_ffi_roundtrip_and_midnight_wraparound() {
        let json = r#"{
          "stops": [
            ["N0", "1", "Porta Nuova", 45.0628, 7.6789, 0],
            ["N1", "2", "Lingotto", 45.0360, 7.6650, 0]
          ],
          "patterns": [{
            "r": "N4U", "sn": "N4", "d": 0, "h": "Lingotto", "s": [0, 1],
            "t": [["n4_tue", 1, 1470, [0, 15], [0, 15]]]
          }],
          "footpaths": [[], []]
        }"#;

        // SAFETY: passing valid static slice and matching free functions.
        unsafe {
            let ver = CStr::from_ptr(deviato_raptor_version()).to_str().unwrap();
            assert!(ver.starts_with("deviato-raptor/"));

            let handle = deviato_raptor_load_timetable(json.as_ptr(), json.len());
            assert!(!handle.is_null());

            let mut req = base_request(25 * 60, 4, None); // Sunday morning 00:25, yesterday was weekday (1)
            req.origin_lat = 45.0628;
            req.origin_lon = 7.6789;
            req.dest_lat = 45.0360;
            req.dest_lon = 7.6650;
            req.yesterday_start_of_day_unix = Some(1_767_222_000 - 86_400);
            req.yesterday_day_mask = Some(1);

            let req_bytes = serde_json::to_vec(&req).unwrap();
            let mut out_len = 0usize;
            let out_ptr = deviato_raptor_plan(handle, req_bytes.as_ptr(), req_bytes.len(), &mut out_len);
            assert!(!out_ptr.is_null());
            assert!(out_len > 0);

            let out_slice = std::slice::from_raw_parts(out_ptr, out_len);
            let out_str = std::str::from_utf8(out_slice).unwrap();
            assert!(out_str.contains("00:30"));

            deviato_raptor_free_bytes(out_ptr, out_len);
            deviato_raptor_free_timetable(handle);
        }
    }

    #[test]
    fn test_arrive_by_and_no_double_walk_footpaths() {
        let arrive_json = r#"{
          "stops": [
            ["A0", "1", "Start", 45.080, 7.660, 0],
            ["A1", "2", "End", 45.050, 7.660, 0]
          ],
          "patterns": [{
            "r": "4U", "sn": "4", "d": 0, "h": "End", "s": [0, 1],
            "t": [
              ["early", 7, 480, [0, 15], [0, 15]],
              ["ideal", 7, 520, [0, 15], [0, 15]],
              ["late",  7, 530, [0, 15], [0, 15]]
            ]
          }],
          "footpaths": [[], []]
        }"#;
        let tt = Timetable::from_bytes(arrive_json.as_bytes()).unwrap();
        let mut req = base_request(9 * 3600, 1, None);
        req.time_mode = QueryTimeMode::ArriveBy;
        let opts = plan_trips(&tt, &req);
        let best = opts.iter().find(|o| o.legs.iter().any(|l| l.leg_type == "transit")).unwrap();
        assert_eq!(
            best.legs.iter().find(|l| l.leg_type == "transit").unwrap().departure_time_label.as_deref(),
            Some("08:40")
        );

        let double_walk_json = r#"{
          "stops": [
            ["S0", "1", "O", 45.080, 7.660, 0],
            ["S1", "2", "H1", 45.070, 7.670, 0],
            ["S2", "3", "H2", 45.0705, 7.672, 0],
            ["S3", "4", "H3", 45.0710, 7.674, 0],
            ["S4", "5", "D", 45.040, 7.670, 0]
          ],
          "patterns": [
            {"r": "A", "sn": "A", "d": 0, "h": "H1", "s": [0, 1], "t": [["tA", 7, 485, [0, 5], [0, 5]]]},
            {"r": "B", "sn": "B", "d": 0, "h": "D", "s": [3, 4], "t": [["tB", 7, 500, [0, 15], [0, 15]]]}
          ],
          "footpaths": [
            [],
            [[2, 180, 200.0]],
            [[3, 180, 200.0]],
            [],
            []
          ]
        }"#;
        let tt_dw = Timetable::from_bytes(double_walk_json.as_bytes()).unwrap();
        let mut req_dw = base_request(8 * 3600, 1, None);
        req_dw.dest_lat = 45.040;
        req_dw.dest_lon = 7.670;
        assert!(plan_trips(&tt_dw, &req_dw).is_empty());
    }

    #[test]
    fn test_benchmark_real_orari_if_present() {
        let Ok(path) = std::env::var("DEVIATO_BENCH_ORARI") else {
            return;
        };
        let gz = std::fs::read(&path).expect("failed to read DEVIATO_BENCH_ORARI");
        let t0 = std::time::Instant::now();
        let tt = Timetable::from_bytes(&gz).expect("failed to parse real orari.bin.gz");
        let load_ms = t0.elapsed().as_secs_f64() * 1000.0;

        let mut req = base_request(14 * 3600, 1, None);
        // Turin Porta Susa -> Politecnico area
        req.origin_lat = 45.0715;
        req.origin_lon = 7.6656;
        req.dest_lat = 45.0623;
        req.dest_lon = 7.6624;

        let q0 = std::time::Instant::now();
        let opts = plan_trips(&tt, &req);
        let query_ms = q0.elapsed().as_secs_f64() * 1000.0;

        eprintln!(
            "BENCH stops={} patterns={} trips={} load_ms={:.2}ms query_ms={:.2}ms options={}",
            tt.stops.len(),
            tt.patterns.len(),
            tt.trips.len(),
            load_ms,
            query_ms,
            opts.len()
        );
        assert!(!opts.is_empty());
    }

    #[test]
    fn test_mcraptor_preserves_less_walking_pareto_alternative() {
        // At hub H (coord 45.060, 7.670):
        // - Path 1: walk 450m to S_FAR -> bus F1 arrives at H at 08:10 -> bus X leaves H at 08:15 -> Dest at 08:25.
        // - Path 2: walk 40m to S_NEAR -> bus N1 arrives at H at 08:12 (2 min slower than F1!) -> STILL catches bus X at 08:15 -> Dest at 08:25 with 410m less walk!
        // Classic 1-label RAPTOR would let F1 overwrite H with 08:10 (450m walk) and drop N1 (08:12, 40m walk)!
        // McRAPTOR must keep BOTH in H's Pareto bag, and Path 2 wins score thanks to 40m walk vs 450m walk.
        let json = r#"{
          "stops": [
            ["S_FAR", "1", "FarStop", 45.0840, 7.6600, 0],
            ["S_NEAR", "2", "NearStop", 45.0803, 7.6600, 0],
            ["H", "3", "Hub", 45.0600, 7.6700, 0],
            ["D", "4", "Dest", 45.0400, 7.6800, 0]
          ],
          "patterns": [
            {"r": "F1U", "sn": "F1", "d": 0, "h": "Hub", "s": [0, 2], "t": [["tf1", 7, 487, [0, 3], [0, 3]]]},
            {"r": "N1U", "sn": "N1", "d": 0, "h": "Hub", "s": [1, 2], "t": [["tn1", 7, 485, [0, 7], [0, 7]]]},
            {"r": "XU",  "sn": "X",  "d": 0, "h": "Dest", "s": [2, 3], "t": [["tx", 7, 495, [0, 10], [0, 10]]]}
          ],
          "footpaths": [[], [], [], []]
        }"#;
        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();
        let mut req = base_request(8 * 3600, 1, None);
        req.origin_lat = 45.0800;
        req.origin_lon = 7.6600;
        req.dest_lat = 45.0400;
        req.dest_lon = 7.6800;
        let opts = plan_trips(&tt, &req);
        let first_lines: Vec<String> = opts
            .iter()
            .filter_map(|o| o.legs.iter().find(|l| l.leg_type == "transit").and_then(|l| l.line.as_ref().map(|ln| ln.short_name.clone())))
            .collect();
        assert!(first_lines.contains(&"N1".to_string()), "McRAPTOR must preserve less-walking N1 branch: {first_lines:?}");
        assert_eq!(first_lines.first().map(String::as_str), Some("N1"));
    }

    #[test]
    fn test_stop_departures_query_and_ffi() {
        let json = r#"{
          "calStart": "2027-01-01",
          "stops": [
            ["S0", "10", "Cap", 45.080, 7.660, 0],
            ["S1", "11", "Mid", 45.070, 7.665, 0],
            ["S2", "12", "End", 45.060, 7.670, 0]
          ],
          "patterns": [{
            "r": "72U", "sn": "72", "d": 0, "h": "Porta Susa", "s": [0, 1, 2],
            "t": [["t72_1", 1, 700, [0, 5, 5], [0, 5, 5], 1]]
          }],
          "footpaths": [[], [], []]
        }"#;

        unsafe {
            let handle = deviato_raptor_load_timetable(json.as_ptr(), json.len());
            assert!(!handle.is_null());

            let cal_ptr = deviato_raptor_calendar_start(handle);
            assert!(!cal_ptr.is_null());
            assert_eq!(CStr::from_ptr(cal_ptr).to_str().unwrap(), "2027-01-01");

            let req = StopDeparturesRequest {
                stop_id: "S1".to_string(),
                route_ids: vec!["72U".to_string()],
                short_names: vec!["72".to_string()],
                direction_id: Some(0),
                default_headsign: "Porta Susa".to_string(),
                skipped_stop_ids: vec!["S2".to_string()],
                queries: vec![StopDepartureDayQuery {
                    start_of_day_unix: 1_767_222_000,
                    day_mask: 1,
                    day_offset: Some(0),
                    base_min: 700,
                }],
            };
            let req_bytes = serde_json::to_vec(&req).unwrap();
            let mut out_len = 0usize;
            let out_ptr = deviato_raptor_stop_departures(handle, req_bytes.as_ptr(), req_bytes.len(), &mut out_len);
            assert!(!out_ptr.is_null());
            let slice = std::slice::from_raw_parts(out_ptr, out_len);
            let out_str = std::str::from_utf8(slice).unwrap();
            assert!(out_str.contains("11:45"));
            assert!(out_str.contains("\"isBeforeBoarding\":true"));
            assert!(out_str.contains("\"isSkipped\":true"));
            let _ = serde_json::from_str::<serde_json::Value>(out_str).unwrap();
            let _resp_type_check: Option<StopDeparturesResponse> = None;

            deviato_raptor_free_bytes(out_ptr, out_len);
            deviato_raptor_free_timetable(handle);
        }
    }

    #[test]
    fn forbids_same_line_transfer_m1_to_m1() {
        // Frequent M1 (every 3 min) + intermediate stop footpath between M1_B and M1_B2
        // must NEVER produce M1 -> M1 (only direct M1).
        let json = r#"{
          "stops": [
            ["M1_A", "1", "Metro Fermi", 45.0800, 7.6600, 1],
            ["M1_B", "2", "Metro Rivoli", 45.0650, 7.6600, 1],
            ["M1_B2", "3", "Metro Rivoli Bis", 45.0652, 7.6602, 1],
            ["M1_C", "4", "Metro Porta Susa", 45.0500, 7.6600, 1]
          ],
          "patterns": [
            {
              "r": "METROU", "sn": "M1", "rt": 1, "d": 0, "h": "Bengasi",
              "s": [0, 1, 3],
              "t": [
                ["m1_1", 7, 482, [0, 5, 5], [0, 5, 5]],
                ["m1_2", 7, 485, [0, 5, 5], [0, 5, 5]],
                ["m1_3", 7, 488, [0, 5, 5], [0, 5, 5]],
                ["m1_4", 7, 491, [0, 5, 5], [0, 5, 5]]
              ]
            },
            {
              "r": "METROU", "sn": "M1", "rt": 1, "d": 0, "h": "Bengasi",
              "s": [2, 3],
              "t": [
                ["m1_b1", 7, 490, [0, 5], [0, 5]],
                ["m1_b2", 7, 493, [0, 5], [0, 5]]
              ]
            }
          ],
          "footpaths": [[], [[2, 40, 30.0]], [[1, 40, 30.0]], []]
        }"#;
        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();
        let req = base_request(8 * 3600, 1, None);
        let opts = plan_trips(&tt, &req);
        assert!(!opts.is_empty(), "expected direct M1 option");
        for opt in &opts {
            let keys: Vec<&str> = opt
                .legs
                .iter()
                .filter(|l| l.leg_type == "transit")
                .filter_map(|l| l.line.as_ref().map(|ln| ln.normalized_key.as_str()))
                .collect();
            let unique: std::collections::HashSet<&str> = keys.iter().copied().collect();
            assert_eq!(
                keys.len(),
                unique.len(),
                "option must never repeat a route/line: {keys:?}"
            );
            assert_eq!(keys, vec!["M1"]);
        }
    }

    #[test]
    fn insert_active_ride_picks_earlier_trip_boarded_downstream() {
        // Trip 1 leaves A at 08:00, reaches B at 08:15, C at 08:25.
        // Trip 2 leaves A at 08:03, reaches B at 08:05, C at 08:12 (earlier at C!).
        // Origin can walk 22m to A (arr ~07:59) or 278m to B (arr ~08:04).
        // At B, active_rides already has Trip 1 (boarded at 08:00 at A, passes B at 08:15);
        // insert_active_ride must compare at B (08:15 vs 08:05) and keep Trip 2 -> arrive 08:12!
        let json = r#"{
          "stops": [
            ["SA", "1", "StopA", 45.0802, 7.6600, 0],
            ["SB", "2", "StopB", 45.0825, 7.6600, 0],
            ["SC", "3", "StopC", 45.0500, 7.6600, 0]
          ],
          "patterns": [{
            "r": "10U", "sn": "10", "rt": 0, "d": 0, "h": "StopC",
            "s": [0, 1, 2],
            "t": [
              ["t_slow", 7, 480, [0, 15, 10], [0, 15, 10]],
              ["t_fast", 7, 483, [0, 2, 7],   [0, 2, 7]]
            ]
          }],
          "footpaths": [[], [], []]
        }"#;
        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();
        let req = base_request(7 * 3600 + 59 * 60, 1, None);
        let opts = plan_trips(&tt, &req);
        assert!(!opts.is_empty());
        let earliest_arrival = opts.iter().map(|o| o.arrival_unix).min().unwrap();
        assert_eq!(
            earliest_arrival,
            req.start_of_day_unix + 492 * 60,
            "expected arrival at 08:12 (492m) via Trip 2 boarded at B"
        );
    }

    #[test]
    fn test_gtfsrt_stop_sequence_delay_and_absolute_time() {
        let json = r#"{
          "stops": [
            ["S0", "1", "Cap", 45.080, 7.660, 0],
            ["S1", "2", "Mid", 45.070, 7.660, 0],
            ["S2", "3", "End", 45.050, 7.660, 0]
          ],
          "patterns": [
            {
              "r": "10U", "sn": "10", "rt": 0, "d": 0, "h": "End",
              "s": [0, 1, 2],
              "t": [["t_seq", 7, 485, [0, 5, 5], [0, 5, 5]]]
            },
            {
              "r": "4U", "sn": "4", "rt": 0, "d": 0, "h": "End",
              "s": [1, 2],
              "t": [["t_abs", 7, 495, [0, 10], [0, 10]]]
            }
          ],
          "footpaths": [[], [], []]
        }"#;
        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();

        // 1) stop_sequence = 1 (pos 0) has +180s delay -> t_seq departs S0 at 08:08 (488m) & propagates to S2 (08:18)
        let mut seq_delays = HashMap::new();
        seq_delays.insert("t_seq".to_string(), HashMap::from([("1".to_string(), 180)]));

        // 2) stop_sequence = 1 (pos 0 on pattern 4U) has absolute unix time = start + 492m (08:12, -3m early vs 08:15!)
        let mut req = base_request(8 * 3600, 1, None);
        let mut seq_times = HashMap::new();
        seq_times.insert(
            "t_abs".to_string(),
            HashMap::from([("1".to_string(), req.start_of_day_unix + 492 * 60)]),
        );
        req.realtime = Some(RealtimeInput {
            stop_delays_by_sequence: seq_delays,
            stop_times_by_sequence: seq_times,
            ..Default::default()
        });

        let opts = plan_trips(&tt, &req);
        let leg10 = opts
            .iter()
            .filter_map(|o| o.legs.iter().find(|l| l.line.as_ref().is_some_and(|ln| ln.short_name == "10")))
            .next()
            .expect("expected line 10");
        assert!(leg10.is_realtime);
        assert_eq!(leg10.departure_time_label.as_deref(), Some("08:08"));
        assert_eq!(leg10.realtime_delay_seconds, Some(180));

        // Walk from (45.080, 7.660) to S1 at (45.070, 7.660) is ~1110m > 650m, so query from S1 for t_abs.
        let mut req_s1 = base_request(8 * 3600 + 8 * 60, 1, None);
        req_s1.origin_lat = 45.070;
        req_s1.realtime = req.realtime.clone();
        let opts_s1 = plan_trips(&tt, &req_s1);
        let leg4 = opts_s1
            .iter()
            .filter_map(|o| o.legs.iter().find(|l| l.line.as_ref().is_some_and(|ln| ln.short_name == "4")))
            .next()
            .expect("expected line 4");
        assert!(leg4.is_realtime);
        assert_eq!(leg4.departure_time_label.as_deref(), Some("08:12"));
        assert_eq!(leg4.realtime_delay_seconds, Some(-180));
    }

    #[test]
    fn test_palina_live_departures_injection_into_raptor() {
        // Line 15 has scheduled 08:04 (no live).
        // Line 72 has scheduled 08:15, but palina `stop_live_departures` reports live GPS at 08:06!
        // RAPTOR must catch 72 at 08:06 with is_realtime = true and rank it ahead of scheduled-only 15.
        let json = r#"{
          "stops": [
            ["S0", "1", "Start", 45.080, 7.660, 0],
            ["S1", "2", "End", 45.050, 7.660, 0]
          ],
          "patterns": [
            {
              "r": "15U", "sn": "15", "rt": 0, "d": 0, "h": "End",
              "s": [0, 1],
              "t": [["t15", 7, 484, [0, 10], [0, 10]]]
            },
            {
              "r": "72U", "sn": "72", "rt": 3, "d": 0, "h": "End",
              "s": [0, 1],
              "t": [["t72", 7, 495, [0, 10], [0, 10]]]
            }
          ],
          "footpaths": [[], []]
        }"#;
        let tt = Timetable::from_bytes(json.as_bytes()).unwrap();
        let mut req = base_request(8 * 3600, 1, None);
        let mut palina = HashMap::new();
        palina.insert(
            "S0".to_string(),
            HashMap::from([("72".to_string(), vec![8 * 3600 + 6 * 60])]),
        );
        req.realtime = Some(RealtimeInput {
            stop_live_departures: palina,
            ..Default::default()
        });

        let opts = plan_trips(&tt, &req);
        let top = opts.first().expect("expected top option");
        let top_leg = top.legs.iter().find(|l| l.leg_type == "transit").unwrap();
        assert_eq!(top_leg.line.as_ref().unwrap().short_name, "72");
        assert!(top_leg.is_realtime);
        assert_eq!(top_leg.departure_time_label.as_deref(), Some("08:06"));
    }
}
