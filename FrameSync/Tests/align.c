#ifdef NDEBUG
#undef NDEBUG
#endif
#include <assert.h>
#include <stdio.h>
#include "../Source/Align.h"

int main(void) {
    unsigned checks = 0;
#define TRY(x) do { assert(x); checks++; } while (0)

    TRY(fabs(fs_align_wrap_ms(0.4, 60) - 0.4) < 1e-9);
    TRY(fabs(fs_align_wrap_ms(16.666666, 60)) < 0.01);
    TRY(fabs(fs_align_wrap_ms(-16.666666, 60)) < 0.01);
    TRY(fabs(fs_align_wrap_ms(9.0, 60) + 7.666666) < 0.02);
    TRY(isnan(fs_align_wrap_ms(1, 0)));

    double near[] = {0.0, 0.4, -0.7, 16.4};
    TRY(fs_align_within(near, 4, 0, 60, 1.0));
    double far[] = {0.0, 1.2, 0.1};
    TRY(!fs_align_within(far, 3, 0, 60, 1.0));
    double missing[] = {0.0, NAN};
    TRY(!fs_align_within(missing, 2, 0, 60, 1.0));
    TRY(!fs_align_within(near, 1, 0, 60, 1.0));

    double rates[] = {59.94, 60000.0 / 1001.0, 59.94};
    TRY(fs_align_rates_match(rates, 3));
    rates[2] = 60;
    TRY(!fs_align_rates_match(rates, 3));

    double drift[] = {0, 10, -30};
    TRY(fs_align_drift_warn(drift, 3, 0, 25));
    drift[2] = -10;
    TRY(!fs_align_drift_warn(drift, 3, 0, 25));

    FSAlign a;
    fs_align_init(&a, 1.0, 3, 5);
    TRY(a.toleranceMs == 1.0 && a.maxAttempts == 3 && a.state == FS_ALIGN_IDLE);
    fs_align_start(&a, 3, 0);
    double okOff[] = {0, 0.2, -0.3}, okDrift[] = {0, 4, -3}, okHz[] = {60, 60, 60};
    TRY(fs_align_after_measure(&a, okOff, okDrift, okHz) == FS_ALIGN_OK);
    TRY(a.attempt == 1);

    fs_align_init(&a, 1.0, 2, 5);
    fs_align_start(&a, 2, 0);
    double bad[] = {0, 3.0};
    TRY(fs_align_after_measure(&a, bad, okDrift, okHz) == FS_ALIGN_RUN);
    TRY(fs_align_after_measure(&a, bad, okDrift, okHz) == FS_ALIGN_FAIL);
    TRY(a.attempt == 2);

    fs_align_init(&a, 0, 0, 0);
    TRY(a.toleranceMs == FS_ALIGN_TOLERANCE_MS && a.maxAttempts == FS_ALIGN_ATTEMPTS);
    fs_align_start(&a, 2, 0);
    fs_align_cancel(&a);
    TRY(a.state == FS_ALIGN_CANCEL);
    TRY(fs_align_after_measure(&a, okOff, okDrift, okHz) == FS_ALIGN_CANCEL);

    printf("%u align-by-retry checks passed\n", checks);
    return 0;
}
