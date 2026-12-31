#pragma once
#include "Timing.h"

// Portable align-by-retry decisions. Offsets are predicted macOS vblank
// phases wrapped to one frame. This does not measure cable timing.
enum { FS_ALIGN_MAX=8 };
enum { FS_ALIGN_IDLE, FS_ALIGN_RUN, FS_ALIGN_OK, FS_ALIGN_FAIL, FS_ALIGN_CANCEL };
#define FS_ALIGN_TOLERANCE_MS 1.0
#define FS_ALIGN_ATTEMPTS 20
#define FS_ALIGN_SETTLE_S 5.0
#define FS_ALIGN_DRIFT_US 25.0

typedef struct {
    double toleranceMs, settleSeconds;
    int maxAttempts, attempt, n, ref, state;
    double offsetMs[FS_ALIGN_MAX], driftUs[FS_ALIGN_MAX], rateHz[FS_ALIGN_MAX];
} FSAlign;

static inline double fs_align_wrap_ms(double offsetMs, double hz) {
    if (!isfinite(offsetMs) || !fs_known(hz)) return NAN;
    return fs_offset(offsetMs / 1000.0, 0, hz);
}
static inline bool fs_align_within(const double offsets[], int n, int ref, double hz, double tol) {
    if (!offsets || n < 2 || n > FS_ALIGN_MAX || ref < 0 || ref >= n || !(tol > 0) || !fs_known(hz))
        return false;
    for (int i = 0; i < n; i++) {
        if (i == ref) continue;
        double wrapped = fs_align_wrap_ms(offsets[i], hz);
        if (!isfinite(wrapped) || fabs(wrapped) > tol) return false;
    }
    return true;
}
static inline bool fs_align_rates_match(const double hz[], int n) {
    if (!hz || n < 2) return false;
    if (!fs_known(hz[0])) return false;
    for (int i = 1; i < n; i++) if (!fs_equal(hz[i], hz[0])) return false;
    return true;
}
static inline bool fs_align_drift_warn(const double drift[], int n, int ref, double limit) {
    if (!drift || n < 2 || ref < 0 || ref >= n || !(limit > 0)) return false;
    for (int i = 0; i < n; i++) {
        if (i == ref) continue;
        if (isfinite(drift[i]) && fabs(drift[i]) >= limit) return true;
    }
    return false;
}
static inline void fs_align_init(FSAlign *a, double tol, int attempts, double settle) {
    if (!a) return;
    *a = (FSAlign){0};
    a->toleranceMs = tol > 0 ? tol : FS_ALIGN_TOLERANCE_MS;
    a->maxAttempts = attempts > 0 ? attempts : FS_ALIGN_ATTEMPTS;
    a->settleSeconds = settle > 0 ? settle : FS_ALIGN_SETTLE_S;
    a->state = FS_ALIGN_IDLE;
    for (int i = 0; i < FS_ALIGN_MAX; i++) {
        a->offsetMs[i] = NAN;
        a->driftUs[i] = NAN;
        a->rateHz[i] = NAN;
    }
}
static inline void fs_align_start(FSAlign *a, int n, int ref) {
    if (!a) return;
    a->n = n; a->ref = ref; a->attempt = 0; a->state = FS_ALIGN_RUN;
}
static inline void fs_align_cancel(FSAlign *a) {
    if (a && a->state == FS_ALIGN_RUN) a->state = FS_ALIGN_CANCEL;
}
static inline int fs_align_after_measure(FSAlign *a, const double offsets[], const double drift[],
                                         const double rates[]) {
    if (!a || a->state != FS_ALIGN_RUN) return a ? a->state : FS_ALIGN_FAIL;
    a->attempt++;
    for (int i = 0; i < a->n && i < FS_ALIGN_MAX; i++) {
        a->offsetMs[i] = offsets ? offsets[i] : NAN;
        a->driftUs[i] = drift ? drift[i] : NAN;
        a->rateHz[i] = rates ? rates[i] : NAN;
    }
    double hz = (a->ref >= 0 && a->ref < a->n) ? a->rateHz[a->ref] : NAN;
    if (!fs_known(hz) && a->n > 0) hz = a->rateHz[0];
    if (fs_align_within(a->offsetMs, a->n, a->ref, hz, a->toleranceMs)) {
        a->state = FS_ALIGN_OK;
        return a->state;
    }
    if (a->attempt >= a->maxAttempts) a->state = FS_ALIGN_FAIL;
    return a->state;
}
static inline const char *fs_align_state_name(int state) {
    const char *names[] = {"idle", "running", "aligned", "failed", "cancelled"};
    return (state >= 0 && state <= FS_ALIGN_CANCEL) ? names[state] : "unknown";
}
