// kern.c : small floating-point loops to measure the FP side by (P1 S4.2), one a build (-DK=n); all in the
// L1 caches, the result left in memory. crt.S calls kern() and stops at `pass`
#define N 128
#define RUN 40
typedef double D;
D a[N], b[N], c[N], x[N]; float fa[N + 16], fb[N], fc[16];
D ma[16][16], mb[16][16], mc[16][16];
D pos[8][3], vel[8][3], mass[8];
volatile D out;
static void init(void) {
    for (int i = 0; i < N; i++) { a[i] = i * 0.5 + 1; b[i] = 3.0 - i * 0.25; c[i] = i; x[i] = 1.0 / (i + 1); fa[i] = i; fb[i] = 0; }
    for (int i = 0; i < 16; i++) { fc[i] = i * 0.125f; for (int j = 0; j < 16; j++) { ma[i][j] = i + j; mb[i][j] = i - j; } }
    for (int i = 0; i < 8; i++) { mass[i] = 1 + i; for (int k = 0; k < 3; k++) { pos[i][k] = i * (k + 1) * 0.7 + k; vel[i][k] = 0; } }
}
void kern(void) {
    init();
    for (int r = 0; r < RUN; r++) {
        __asm__ volatile("" ::: "memory");       // (every round runs)
#if K == 0          // axpy
        for (int i = 0; i < N; i++) a[i] += 1.0000001 * b[i];
#elif K == 1        // dot product, one sum: the latency of the add
        D s = 0; for (int i = 0; i < N; i++) s += a[i] * b[i]; out = s;
#elif K == 2        // matrix multiply, i k j
        if (r >= RUN / 8) break;
        for (int i = 0; i < 16; i++) for (int k = 0; k < 16; k++) { D t = ma[i][k]; for (int j = 0; j < 16; j++) mc[i][j] += t * mb[k][j]; }
#elif K == 3        // a FIR filter of 16 taps, single
        if (r >= RUN / 8) break;
        for (int i = 0; i < N - 16; i++) { float s = 0; for (int j = 0; j < 16; j++) s += fa[i + j] * fc[j]; fb[i] = s; }
#elif K == 4        // bodies that attract each other: a square root and a divide a pair
        for (int i = 0; i < 8; i++) for (int j = i + 1; j < 8; j++) {
            D dx = pos[i][0] - pos[j][0], dy = pos[i][1] - pos[j][1], dz = pos[i][2] - pos[j][2], d2 = dx * dx + dy * dy + dz * dz + 0.01;
            D m = 0.001 / (d2 * __builtin_sqrt(d2));
            vel[i][0] -= dx * mass[j] * m; vel[i][1] -= dy * mass[j] * m; vel[i][2] -= dz * mass[j] * m;
            vel[j][0] += dx * mass[i] * m; vel[j][1] += dy * mass[i] * m; vel[j][2] += dz * mass[i] * m;
        }
#elif K == 5        // a stencil of 3
        for (int i = 1; i < N - 1; i++) c[i] = 0.25 * a[i - 1] + 0.5 * a[i] + 0.25 * a[i + 1];
#elif K == 6        // the largest, with a branch; conversions
        D m = -1; long s = 0; for (int i = 0; i < N; i++) { if (x[i] * a[i] > m) m = x[i] * a[i]; s += (long)a[i]; } out = m + s;
#elif K == 7        // a polynomial (Horner), a vector of arguments
        for (int i = 0; i < N; i++) { D t = x[i]; c[i] = ((((t * 0.1 + 0.2) * t + 0.3) * t + 0.4) * t + 0.5) * t + 0.6; }
#endif
    }
}
