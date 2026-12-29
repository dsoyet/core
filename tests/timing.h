/* Guest-side CPU times. Neither timestamp estimates display latency. */
static LARGE_INTEGER clock_hz, started, before_present;
static void start_timing(void) {
    QueryPerformanceFrequency(&clock_hz);
    QueryPerformanceCounter(&started);
}
static void begin_present(void) {
    QueryPerformanceCounter(&before_present);
}
static void end_present(void) {
    LARGE_INTEGER now;
    QueryPerformanceCounter(&now);
    printf("elapsed_us=%lld present_us=%lld\n",
           (now.QuadPart-started.QuadPart)*1000000/clock_hz.QuadPart,
           (now.QuadPart-before_present.QuadPart)*1000000/clock_hz.QuadPart);
}
