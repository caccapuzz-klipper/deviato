#ifndef DEVIATO_RAPTOR_H
#define DEVIATO_RAPTOR_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

typedef struct RaptorTimetableHandle RaptorTimetableHandle;

const char * _Nonnull deviato_raptor_version(void);
const char * _Nullable deviato_raptor_calendar_start(const RaptorTimetableHandle * _Nullable handle);
RaptorTimetableHandle * _Nullable deviato_raptor_load_timetable(const uint8_t * _Nullable ptr, size_t len);
void deviato_raptor_free_timetable(RaptorTimetableHandle * _Nullable handle);
uint8_t * _Nullable deviato_raptor_plan(
    const RaptorTimetableHandle * _Nullable handle,
    const uint8_t * _Nullable req_ptr,
    size_t req_len,
    size_t * _Nullable out_len
);
uint8_t * _Nullable deviato_raptor_stop_departures(
    const RaptorTimetableHandle * _Nullable handle,
    const uint8_t * _Nullable req_ptr,
    size_t req_len,
    size_t * _Nullable out_len
);
void deviato_raptor_free_bytes(uint8_t * _Nullable ptr, size_t len);

#ifdef __cplusplus
}
#endif

#endif /* DEVIATO_RAPTOR_H */
