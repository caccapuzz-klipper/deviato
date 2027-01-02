use crate::model::{
    PlanRequest, PlanResponse, StopDeparturesRequest, StopDeparturesResponse,
};
use crate::raptor::{plan_trips, query_stop_departures};
use crate::timetable::Timetable;
use std::ffi::c_char;
use std::panic::{catch_unwind, AssertUnwindSafe};
use std::ptr;
use std::slice;

const VERSION_CSTR: &[u8] = b"deviato-raptor/0.2.0\0";

#[repr(C)]
pub struct RaptorTimetableHandle {
    timetable: Timetable,
}

#[no_mangle]
pub extern "C" fn deviato_raptor_version() -> *const c_char {
    VERSION_CSTR.as_ptr().cast::<c_char>()
}

/// Returns the `calStart` (`YYYY-MM-DD`) string stored inside `handle`, or null if absent.
///
/// # Safety
/// - `handle` must be null or a valid pointer returned by `deviato_raptor_load_timetable`.
/// - The returned pointer borrows from `handle` and remains valid while `handle` is alive.
#[no_mangle]
pub unsafe extern "C" fn deviato_raptor_calendar_start(
    handle: *const RaptorTimetableHandle,
) -> *const c_char {
    if handle.is_null() {
        return ptr::null();
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller guarantees `handle` is valid.
        let tt = unsafe { &(*handle).timetable };
        tt.calendar_start_cstr
            .as_ref()
            .map_or(ptr::null(), |s| s.as_ptr())
    }));
    result.unwrap_or(ptr::null())
}

/// Parses `orari.bin.gz` (raw gzip or decompressed JSON) into an opaque `RaptorTimetableHandle`.
///
/// # Safety
/// - `ptr` must point to at least `len` readable bytes (or be null when `len == 0`).
/// - The returned pointer must be released once with `deviato_raptor_free_timetable`.
#[no_mangle]
pub unsafe extern "C" fn deviato_raptor_load_timetable(
    ptr: *const u8,
    len: usize,
) -> *mut RaptorTimetableHandle {
    if ptr.is_null() || len == 0 {
        return ptr::null_mut();
    }
    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller guarantees `ptr` is valid for `len` bytes.
        let bytes = unsafe { slice::from_raw_parts(ptr, len) };
        match Timetable::from_bytes(bytes) {
            Ok(timetable) => Box::into_raw(Box::new(RaptorTimetableHandle { timetable })),
            Err(_) => ptr::null_mut(),
        }
    }));
    result.unwrap_or(ptr::null_mut())
}

/// Frees a `RaptorTimetableHandle` created by `deviato_raptor_load_timetable`.
///
/// # Safety
/// - `handle` must be null or a valid non-dangling pointer returned by `deviato_raptor_load_timetable`.
#[no_mangle]
pub unsafe extern "C" fn deviato_raptor_free_timetable(handle: *mut RaptorTimetableHandle) {
    if handle.is_null() {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller transfers exclusive ownership back to Rust.
        drop(unsafe { Box::from_raw(handle) });
    }));
}

/// Runs a multi-window RAPTOR routing query on `handle` using JSON-encoded `PlanRequest` bytes,
/// returning a heap-allocated JSON buffer (`PlanResponse`) and storing its length in `out_len`.
///
/// # Safety
/// - `handle` must be a valid pointer returned by `deviato_raptor_load_timetable`.
/// - `req_ptr` must be valid for `req_len` readable bytes.
/// - `out_len` must be a valid non-null writable pointer.
/// - The returned buffer must be freed once with `deviato_raptor_free_bytes(ptr, *out_len)`.
#[no_mangle]
pub unsafe extern "C" fn deviato_raptor_plan(
    handle: *const RaptorTimetableHandle,
    req_ptr: *const u8,
    req_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if handle.is_null() || req_ptr.is_null() || req_len == 0 || out_len.is_null() {
        return ptr::null_mut();
    }

    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller guarantees `handle` is live and immutable for this call,
        // `req_ptr` covers `req_len` bytes, and `out_len` is writable.
        let tt = unsafe { &(*handle).timetable };
        let req_bytes = unsafe { slice::from_raw_parts(req_ptr, req_len) };
        let Ok(req) = serde_json::from_slice::<PlanRequest>(req_bytes) else {
            return ptr::null_mut();
        };
        let options = plan_trips(tt, &req);
        let resp = PlanResponse { options };
        let Ok(json_vec) = serde_json::to_vec(&resp) else {
            return ptr::null_mut();
        };
        let mut boxed = json_vec.into_boxed_slice();
        let len = boxed.len();
        let raw_ptr = boxed.as_mut_ptr();
        std::mem::forget(boxed);
        unsafe { *out_len = len };
        raw_ptr
    }));

    result.unwrap_or(ptr::null_mut())
}

/// Extracts GTFS scheduled departure runs for a single stop and target line set.
///
/// # Safety
/// - `handle` must be a valid pointer returned by `deviato_raptor_load_timetable`.
/// - `req_ptr` must be valid for `req_len` readable bytes.
/// - `out_len` must be a valid non-null writable pointer.
/// - The returned buffer must be freed once with `deviato_raptor_free_bytes(ptr, *out_len)`.
#[no_mangle]
pub unsafe extern "C" fn deviato_raptor_stop_departures(
    handle: *const RaptorTimetableHandle,
    req_ptr: *const u8,
    req_len: usize,
    out_len: *mut usize,
) -> *mut u8 {
    if handle.is_null() || req_ptr.is_null() || req_len == 0 || out_len.is_null() {
        return ptr::null_mut();
    }

    let result = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: caller guarantees `handle` is live and immutable for this call,
        // `req_ptr` covers `req_len` bytes, and `out_len` is writable.
        let tt = unsafe { &(*handle).timetable };
        let req_bytes = unsafe { slice::from_raw_parts(req_ptr, req_len) };
        let Ok(req) = serde_json::from_slice::<StopDeparturesRequest>(req_bytes) else {
            return ptr::null_mut();
        };
        let runs = query_stop_departures(tt, &req);
        let resp = StopDeparturesResponse { runs };
        let Ok(json_vec) = serde_json::to_vec(&resp) else {
            return ptr::null_mut();
        };
        let mut boxed = json_vec.into_boxed_slice();
        let len = boxed.len();
        let raw_ptr = boxed.as_mut_ptr();
        std::mem::forget(boxed);
        unsafe { *out_len = len };
        raw_ptr
    }));

    result.unwrap_or(ptr::null_mut())
}

/// Frees a byte buffer previously returned by `deviato_raptor_plan` or `deviato_raptor_stop_departures`.
///
/// # Safety
/// - `ptr` and `len` must match the exact pointer and length produced by `deviato_raptor_plan`.
#[no_mangle]
pub unsafe extern "C" fn deviato_raptor_free_bytes(ptr: *mut u8, len: usize) {
    if ptr.is_null() || len == 0 {
        return;
    }
    let _ = catch_unwind(AssertUnwindSafe(|| {
        // SAFETY: pointer and length came from `Box<[u8]>::into_raw` with matching size.
        let slice_ptr = ptr::slice_from_raw_parts_mut(ptr, len);
        drop(unsafe { Box::from_raw(slice_ptr) });
    }));
}
