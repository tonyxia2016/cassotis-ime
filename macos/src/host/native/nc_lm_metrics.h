// Optional counters for a controlled measurement interval in one runtime.
// Counts are cumulative, including failed backend submissions. No input text.
#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
enum { NC_LM_SCORE, NC_LM_NEXT, NC_LM_QUERY, NC_LM_CONTINUE, NC_LM_CORRECT, NC_LM_CORRECT_WITH, NC_LM_OPERATIONS };
enum { NC_LM_CALLS, NC_LM_RUNS, NC_LM_GRAPHS, NC_LM_INPUT_ROWS, NC_LM_CONVERTED_ROWS,
       NC_LM_LOCK_NS, NC_LM_GRAPH_NS, NC_LM_CONVERT_NS, NC_LM_MEMO_LOOKUP_HITS, NC_LM_METRICS };
typedef struct { uint64_t values[NC_LM_OPERATIONS][NC_LM_METRICS]; } nc_lm_metrics_v1;
void nc_lm_measure_v1(int enabled);
void nc_lm_snapshot_v1(nc_lm_metrics_v1 *out);
#ifdef __cplusplus
}
#endif
