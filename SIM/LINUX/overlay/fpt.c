/*---------------------------------------------------------------------------
// fpt.c : floating point under Linux (P1 S4.3), run by l1.sh; static, rv64gc_zfh / lp64d
//
//   1 yield     3 processes, each with its own values in f0 .. f31 and its own fcsr (rounding mode and
//               flags), changing places by sched_yield; every register compared after each
//   2 tick      the same without a system call: the timer changes them
//   3 fork      the child has the parent's registers and fcsr
//   4 signal    a handler that writes all of them; the interrupted code's are back afterwards
//   5 libm      sin, exp, log, pow, sqrt, strtod, printf against known values
//   6 fenv      the flags and the rounding modes, by the C library
//   7 unaligned FP loads and stores over a word's end (OpenSBI does them)
//   8 half      _Float16 arithmetic (Zfh)
// Prints a line a part, then "FPT PASS" or "FPT FAIL"; the exit code is the number of failures.
//-------------------------------------------------------------------------*/
#include <fenv.h>
#include <math.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <unistd.h>

#define R8(X, a, b, c, d, e, f, g, h) X(a) X(b) X(c) X(d) X(e) X(f) X(g) X(h)
#define ALL(X) R8(X, 0, 1, 2, 3, 4, 5, 6, 7) R8(X, 8, 9, 10, 11, 12, 13, 14, 15) \
               R8(X, 16, 17, 18, 19, 20, 21, 22, 23) R8(X, 24, 25, 26, 27, 28, 29, 30, 31)
#define LD(n) "fld f" #n ", 8*" #n "(%[in])\n"
#define ST(n) "fsd f" #n ", 8*" #n "(%[out])\n"
#define CL(n) "f" #n,
#define FREGS "f0", "f1", "f2", "f3", "f4", "f5", "f6", "f7", "f8", "f9", "f10", "f11", "f12", "f13", "f14", "f15", "f16", \
              "f17", "f18", "f19", "f20", "f21", "f22", "f23", "f24", "f25", "f26", "f27", "f28", "f29", "f30", "f31"

static void pat(uint64_t *p, uint64_t s) { for (int i = 0; i < 32; i++) p[i] = (s + i) * 0x9e3779b97f4a7c15ull; }

/* all registers and fcsr set, then `how`: a system call n times, or a loop of n; then all of them read */
static int hold(uint64_t seed, unsigned fcsr, long nr, long n)
{
    uint64_t in[32], out[32]; unsigned long fo;
    pat(in, seed); memset(out, 0, sizeof out);
    register long a7 asm("a7") = nr, a0 asm("a0") = 0;
    if (nr >= 0)
        asm volatile(ALL(LD) "fscsr %[fi]\n1: ecall\naddi %[n], %[n], -1\nbnez %[n], 1b\nfrcsr %[fo]\n" ALL(ST)
                     : [fo] "=&r"(fo), [n] "+r"(n), "+r"(a0) : [in] "r"(in), [out] "r"(out), [fi] "r"((unsigned long)fcsr), "r"(a7) : "memory", FREGS);
    else
        asm volatile(ALL(LD) "fscsr %[fi]\n1: addi %[n], %[n], -1\nbnez %[n], 1b\nfrcsr %[fo]\n" ALL(ST)
                     : [fo] "=&r"(fo), [n] "+r"(n) : [in] "r"(in), [out] "r"(out), [fi] "r"((unsigned long)fcsr) : "memory", FREGS);
    asm volatile("fscsr x0");
    return memcmp(in, out, sizeof in) != 0 || fo != fcsr;
}
static int three(long nr, long n)
{
    int bad = 0, s;
    for (int k = 0; k < 3; k++)
        if (fork() == 0) { int b = 0; for (int i = 0; i < 4; i++) b |= hold(1000 * k + i + 1, (k + 1) << 5 | (k * 9 + 1 + i), nr, n); _exit(b); }
    for (int k = 0; k < 3; k++) { wait(&s); bad += s != 0; }
    return bad;
}
static int forked(void)
{
    uint64_t in[32], out[32]; unsigned long fo; int s;
    pat(in, 77); memset(out, 0, sizeof out);
    register long a7 asm("a7") = SYS_clone, a0 asm("a0") = SIGCHLD, a1 asm("a1") = 0, a2 asm("a2") = 0, a3 asm("a3") = 0, a4 asm("a4") = 0;
    asm volatile(ALL(LD) "fscsr %[fi]\necall\nfrcsr %[fo]\n" ALL(ST)
                 : [fo] "=&r"(fo), "+r"(a0) : [in] "r"(in), [out] "r"(out), [fi] "r"(0x6aul), "r"(a7), "r"(a1), "r"(a2), "r"(a3), "r"(a4) : "memory", FREGS);
    long pid = a0;                               /* (before any call) */
    asm volatile("fscsr x0");
    int bad = memcmp(in, out, sizeof in) != 0 || fo != 0x6a;
    if (pid == 0) _exit(bad);
    if (pid < 0) return 1;
    wait(&s);
    return bad + (s != 0);
}
static volatile int hits;
static void handler(int sig) { (void)sig; uint64_t z[32]; pat(z, 5000 + hits); asm volatile(ALL(LD) "fscsr %[f]\n" : : [in] "r"(z), [f] "r"(0x5ful) : FREGS); hits++; }
static int signalled(void)
{
    uint64_t in[32], out[32]; unsigned long fo; int bad = 0; long pid = getpid();
    signal(SIGUSR1, handler);
    for (int i = 0; i < 5; i++) {
        pat(in, 300 + i); memset(out, 0, sizeof out);
        register long a7 asm("a7") = SYS_kill, a0 asm("a0") = pid, a1 asm("a1") = SIGUSR1;
        asm volatile(ALL(LD) "fscsr %[fi]\necall\nfrcsr %[fo]\n" ALL(ST)
                     : [fo] "=&r"(fo), "+r"(a0) : [in] "r"(in), [out] "r"(out), [fi] "r"(0x21ul + i), "r"(a7), "r"(a1) : "memory", FREGS);
        asm volatile("fscsr x0");
        bad += memcmp(in, out, sizeof in) != 0 || fo != 0x21ul + i;
    }
    return bad + (hits != 5);
}
static int near(double a, double b) { return fabs(a - b) <= fabs(b) * 4e-16; }
static int libm(void)
{
    volatile double x = 0.5, t = 10.0; char s[128]; int bad = 0;
    bad += !near(sin(x), 0.47942553860420300);
    bad += !near(cos(x), 0.87758256189037272);
    bad += !near(exp(x), 1.6487212707001282);
    bad += !near(log(t), 2.3025850929940457);
    bad += !near(pow(t, x), 3.1622776601683795);
    bad += sqrt(t) != 3.1622776601683795;
    bad += strtod("0.1", 0) != 0.1 || strtod("1e-310", 0) != 1e-310 || strtof("3.4e38", 0) != 3.4e38f;
    snprintf(s, sizeof s, "%.17g %.3f %a %e", 0.1 * t / 3, -1234.5678 * x * 2, 1.0 / 3, 1e-310);
    if (strcmp(s, "0.33333333333333331 -1234.568 0x1.5555555555555p-2 1.000000e-310")) { bad++; printf("  %s\n", s); }
    return bad;
}
static int fenv(void)
{
    volatile double a = 1.0, b = 3.0, z = 0.0, r; int bad = 0;
    static const int M[] = {FE_TONEAREST, FE_TOWARDZERO, FE_DOWNWARD, FE_UPWARD};
    static const double Q[] = {0x1.5555555555555p-2, 0x1.5555555555555p-2, 0x1.5555555555555p-2, 0x1.5555555555556p-2};
    for (int i = 0; i < 4; i++) { fesetround(M[i]); r = a / b; bad += r != Q[i] || fegetround() != M[i]; }
    fesetround(FE_TONEAREST);
    feclearexcept(FE_ALL_EXCEPT); r = a / z; bad += fetestexcept(FE_ALL_EXCEPT) != FE_DIVBYZERO || !isinf(r);
    feclearexcept(FE_ALL_EXCEPT); r = z / z; bad += fetestexcept(FE_ALL_EXCEPT) != FE_INVALID || !isnan(r);
    feclearexcept(FE_ALL_EXCEPT); r = a / b; bad += fetestexcept(FE_ALL_EXCEPT) != FE_INEXACT;
    feclearexcept(FE_ALL_EXCEPT);
    return bad;
}
static int unaligned(void)
{
    static uint8_t m[64] __attribute__((aligned(64))); int bad = 0;
    for (int o = 1; o < 8; o++) {
        double d = 1.0 / o, e; float f = 3.0f / o, g;
        asm volatile("fsd %[d], 0(%[p])\nfld %[e], 0(%[p])\nfsw %[f], 24(%[p])\nflw %[g], 24(%[p])"
                     : [e] "=&f"(e), [g] "=&f"(g) : [d] "f"(d), [f] "f"(f), [p] "r"(m + 8 + o) : "memory");
        bad += e != d || g != f || memcmp(m + 8 + o, &d, 8) || memcmp(m + 32 + o, &f, 4);
    }
    return bad;
}
static int half(void)
{
    volatile _Float16 a = 1.5f16, b = 0.1f16; volatile _Float16 s = a * b + a; double d = s;
    return d != 0x1.a68p+0;                 /* 0x1.a664p+0, rounded */
}
int main(void)
{
    int f, bad = 0;
    setvbuf(stdout, 0, _IOLBF, 0);
#define T(n, e) f = (e); printf("fpt %-9s %s\n", n, f ? "FAIL" : "ok"); bad += f
    T("yield", three(SYS_sched_yield, 40));
    T("tick", three(-1, 400000));
    T("fork", forked());
    T("signal", signalled());
    T("libm", libm());
    T("fenv", fenv());
    T("unaligned", unaligned());
    T("half", half());
    printf("FPT %s\n", bad ? "FAIL" : "PASS");
    return bad;
}
