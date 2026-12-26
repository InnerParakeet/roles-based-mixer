// RoleBusDuckDSP: finds the speech in a dialogue bus and works out the ducking curve for another bus. Plain C, no Final Cut calls
// (also compiled alone by ../ducking/detect/ctest.m, which compares it with the Python prototype ../ducking/detect/duck.py).
// Everything works on 10 ms frames of 48 kHz stereo. Per frame the reader keeps: e = band energy (dB), k = LUFS-weighted power, v = has a pitch,
// s = how sure macOS is that this is speech (0..254, 255 = not checked).
#include <math.h>
#include <stdlib.h>
#include <string.h>
#define DK_HOP 480
#define DK_FPS 100.0
typedef struct { double a, b, lev; } DKSeg;                       // speech, seconds
typedef struct { double a, b, V, x; int phrase; } DKLine;         // one voice talking: level V, x = voice minus music, later its dip (dB)
typedef struct { double t, g; } DKKey;                            // seconds, linear gain
typedef struct { double amount, down, up, bridge; int follow; } DKSet;
static const double kDKBand[4][6] = {      // Butterworth band pass 140..4000 Hz, order 4, 48 kHz
    {0.0022757856029130322,0.0045515712058260644,0.0022757856029130322,1.0,-1.2288634452855536,0.3958007260875325},
    {1.0,2.0,1.0,1.0,-1.4731185244962264,0.6966497532184149},
    {1.0,-2.0,1.0,1.0,-1.9647057144130091,0.9650781846995554},
    {1.0,-2.0,1.0,1.0,-1.9864216313172303,0.986761280383258}
};
static const double kDKK[2][6] = { {1.53512485958697,-2.69169618940638,1.19839281085285,1,-1.69065929318241,.73248077421585}, {1,-2,1,1,-1.99004745483398,.99007225036621} };
static double dk_db(double x) { return 20 * log10(x > 1e-6 ? x : 1e-6); }
static void dk_biquad(const double c[6], double *x, long n, int back) {
    double z1 = 0, z2 = 0; for (long i = 0; i < n; i++) { double *p = back ? x + n - 1 - i : x + i, v = *p, o = c[0]*v + z1; z1 = c[1]*v - c[4]*o + z2; z2 = c[2]*v - c[5]*o; *p = o; }
}
// x: interleaved stereo, pad + cnt*480 + pad frames (pad lets the filters settle and look ahead). Writes cnt frames. e / v may be NULL (music: only k).
static void dk_features(const float *x, long pad, long cnt, float *e, float *k, unsigned char *v) {
    long n = 2 * pad + cnt * DK_HOP; double *w = malloc((n + 1) * sizeof(double));
    for (long f = 0; f < cnt; f++) k[f] = 0;
    for (int c = 0; c < 2; c++) { for (long i = 0; i < n; i++) w[i] = x[2*i+c]; dk_biquad(kDKK[0], w, n, 0); dk_biquad(kDKK[1], w, n, 0);
        for (long f = 0; f < cnt; f++) { double q = 0; const double *p = w + pad + f * DK_HOP; for (int i = 0; i < DK_HOP; i++) q += p[i] * p[i]; k[f] += (float)(q / DK_HOP); } }
    if (e) {
        for (long i = 0; i < n; i++) w[i] = .5 * ((double)x[2*i] + x[2*i+1]);
        for (int b = 0; b < 2; b++) for (int s = 0; s < 4; s++) dk_biquad(kDKBand[s], w, n, b);
        long nl = n / 6; float *lo = malloc((nl + 1) * sizeof(float)); for (long i = 0; i < nl; i++) lo[i] = (float)w[i * 6];
        for (long f = 0; f < cnt; f++) {
            double q = 0; const double *p = w + pad + f * DK_HOP; for (int i = 0; i < DK_HOP; i++) q += p[i] * p[i]; e[f] = (float)dk_db(sqrt(q / DK_HOP)); v[f] = 0;
            if (e[f] < -75) continue;
            long c0 = pad / 6 + f * 80 - 120; if (c0 < 0) c0 = 0; if (c0 + 320 > nl) continue;
            float s[320], m = 0; for (int i = 0; i < 320; i++) m += lo[c0+i]; m /= 320; float en = 0; for (int i = 0; i < 320; i++) { s[i] = lo[c0+i] - m; en += s[i]*s[i]; }
            if (en < 1e-9f) continue;
            for (int lag = 20; lag < 107; lag++) { float ac = 0; for (int i = 0; i < 320 - lag; i++) ac += s[i] * s[i+lag]; if (ac > .5f * en) { v[f] = 1; break; } }      // pitch between 75 and 400 Hz
        }
        free(lo);
    }
    free(w);
}
static int dk_cmpf(const void *a, const void *b) { float x = *(const float *)a, y = *(const float *)b; return x < y ? -1 : x > y; }
static double dk_pct(float *w, long n, double p) { if (n < 1) return -70; qsort(w, n, sizeof(float), dk_cmpf); double r = p / 100 * (n - 1); long i = (long)r; return i + 1 < n ? w[i] + (w[i+1] - w[i]) * (r - i) : w[n-1]; }
static double dk_level(const float *e, long a, long b) { float m = -1e9f; for (long i = a; i < b; i++) if (e[i] > m) m = e[i]; double q = 0; long c = 0; for (long i = a; i < b; i++) if (e[i] > m - 15) { q += pow(10, e[i] / 10.0); c++; } return c ? 10 * log10(q / c) : -120; }
// raw e, v, s for n frames -> speech parts (malloc'ed). s may be NULL.
static long dk_speech(const float *raw, const unsigned char *v, const unsigned char *sure, long n, DKSeg **out) {
    *out = NULL; if (n < 20) return 0;
    float *e = malloc(n * sizeof(float)), *t = malloc((n > 1300 ? n : 1300) * sizeof(float)); for (long i = 0; i < n; i++) e[i] = ((i ? raw[i-1] : 0) + raw[i] + (i + 1 < n ? raw[i+1] : 0)) / 3;
    long c = 0; for (long i = 0; i < n; i++) if (e[i] > -70) t[c++] = e[i];
    if (c < 20) { free(e); free(t); return 0; }
    double hi = dk_pct(t, c, 90); long (*r)[2] = malloc((n / 2 + 2) * sizeof *r); long nr = 0; int on = 0; double fl = -70;
    for (long i = 0; i < n; i++) {
        if (i % 50 == 0) { c = 0; for (long j = i > 600 ? i - 600 : 0; j < n && j < i + 600; j++) if (e[j] > -70) t[c++] = e[j]; fl = c > 50 ? dk_pct(t, c, 8) : -70; }      // floor of the surrounding 12 s
        double up = fmin(fmax(fl + 9, hi - 38), hi - 12); int k = e[i] > (on ? up - 4 : up);
        if (k && !on) { if (nr && i - r[nr-1][1] < 25) nr--; else r[nr][0] = i; nr++; }       // syllables closer than 250 ms are one part
        if (k) r[nr-1][1] = i + 1;
        on = k;
    }
    DKSeg *o = malloc((nr + 1) * sizeof *o); long no = 0; int prev = 0;
    for (long i = 0; i < nr; i++) {
        long a = r[i][0], b = r[i][1]; int cnt = 0; for (long f = a; f < b; f += 2) cnt += 2 * v[f];
        int ok = b - a >= 12 && cnt >= 8;
        if (!ok && prev && b - a >= 12 && b - a < 100 && a - r[i-1][1] < 50 && dk_level(e, a, b) > dk_level(e, r[i-1][0], r[i-1][1]) - 15) ok = 1;      // creaky last word: no clear pitch
        prev = ok; if (!ok) continue;
        if (sure) { long x = a + 7, y = b - 5; if (y <= x) { x = (a + b) / 2; y = x + 1; } int m = 0; for (long f = x; f < y && f < n; f++) if (sure[f] > m) m = sure[f]; if (m < 115) continue; }      // 0.45: macOS says this is not speech (phone, music)
        o[no++] = (DKSeg){ (a > 3 ? a - 3 : 0) / DK_FPS, (b + 5) / DK_FPS, dk_level(e, a, b) };
    }
    free(e); free(t); free(r); *out = o; return no;
}
static double dk_talk(const double *p, long n, double a, double b) { long i = (long)(a * 100), j = (long)(b * 100); if (j < i + 1) j = i + 1; if (j > n) j = n; if (i >= j) return -120; double m = 0, q = 0; long c = 0;
    for (long f = i; f < j; f++) if (p[f] > m) m = p[f]; for (long f = i; f < j; f++) if (p[f] > m * .03) { q += p[f]; c++; } return -.691 + 10 * log10((c ? q / c : 0) + 1e-12); }
typedef struct { DKLine *l; long n, cap; } DKLines;
static void dk_push(DKLines *L, double a, double b) { if (L->n == L->cap) { L->cap = L->cap ? L->cap * 2 : 64; L->l = realloc(L->l, L->cap * sizeof(DKLine)); } L->l[L->n++] = (DKLine){ a, b, 0, 0, 0 }; }
static void dk_split(const double *p, long n, double a, double b, DKLines *L) {      // one speaker answers another without a pause: cut where the level changes by 8 dB
    const double w = 1.2; if (b - a < 1.8) { dk_push(L, a, b); return; }
    long m = (long)ceil((b - .5 + .001 - (a + .5)) / .05); if (m < 1) { dk_push(L, a, b); return; } double *D = malloc(m * sizeof(double)); long i = 0;
    for (long j = 0; j < m; j++) { double x = a + .5 + j * .05; D[j] = dk_talk(p, n, fmax(a, x - w), x) - dk_talk(p, n, x, fmin(b, x + w)); if (fabs(D[j]) > fabs(D[i])) i = j; }
    double top = fabs(D[i]), sg = D[i] < 0 ? -1 : 1; if (top < 8) { free(D); dk_push(L, a, b); return; }
    if (sg > 0) { for (long j = 0; j < m; j++) if (D[j] * sg > top - 3) { i = j; break; } } else { for (long j = m - 1; j >= 0; j--) if (D[j] * sg > top - 3) { i = j; break; } }
    long f = (long)((a + .5 + i * .05 - .3) * 100); if (f < 0) f = 0; double best = 1e99; long bi = 3; free(D);
    for (long j = 3; j < 57; j++) { double s = 0; for (long q = j - 2; q <= j + 2; q++) if (f + q < n && q < 60) s += p[f+q]; if (s < best) { best = s; bi = j; } }
    double x = fmin(b - .4, fmax(a + .4, (f + bi) / DK_FPS)); dk_split(p, n, a, x, L); dk_split(p, n, x, b, L);
}
static double dk_dip(double x, double am) { return fmax(-30, fmin(0, x - 40 * am)) * fmin(1, am / .1); }
typedef struct { double v, w; } DKW; static int dk_cmpw(const void *a, const void *b) { double x = ((const DKW *)a)->v, y = ((const DKW *)b)->v; return x < y ? -1 : x > y; }
static double dk_median(DKW *w, long n) { qsort(w, n, sizeof *w, dk_cmpw); double t = 0, c = 0; for (long i = 0; i < n; i++) t += w[i].w; for (long i = 0; i < n; i++) { c += w[i].w; if (c >= t / 2) return w[i].v; } return n ? w[n-1].v : 0; }
typedef struct { DKKey *k; long n, cap; } DKKeys;
static void dk_key(DKKeys *K, double t, double dB) { if (K->n && t <= K->k[K->n-1].t + .004) return; if (K->n == K->cap) { K->cap = K->cap ? K->cap * 2 : 128; K->k = realloc(K->k, K->cap * sizeof(DKKey)); } K->k[K->n++] = (DKKey){ round(t * 1e4) / 1e4, pow(10, dB / 20) }; }
static double dk_s(double u) { return u * u * (3 - 2 * u); }
static void dk_ramp(DKKeys *K, double t0, double t1, double g0, double g1) { for (int i = 0; i < 7; i++) { double u = i / 6.0; dk_key(K, t0 + (t1 - t0) * u, g0 + (g1 - g0) * dk_s(u)); } }
// songs: na pairs (start, end) sorted by start (may be 0). depth[] receives one dip per song. pv / pm = weighted power of voice / music with the faders' reference applied.
static double dk_depth(double t, const double (*B)[2], const double *D, long ns) { double v = D[0]; for (long i = 0; i + 1 < ns; i++) { double u = fmin(1, fmax(0, (t - B[i][0]) / (B[i][1] - B[i][0]))); v += (D[i+1] - D[i]) * dk_s(u); } return v; }
static long dk_duck(const double *pv, const double *pm, long n, const DKSeg *seg, long nseg, const double (*songs)[2], long ns, DKSet S, DKKey **out, double *lowest) {
    *out = NULL; if (lowest) *lowest = 0; if (!nseg) return 0;
    DKLines M = {0}, L = {0};
    for (long i = 0; i < nseg; i++) {                      // short bits belong to the line next to them
        double a = seg[i].a, b = seg[i].b; DKLine *q = M.n ? &M.l[M.n-1] : NULL;
        if (q && a - q->b < .9 && (b - a < .8 || q->b - q->a < .8)) q->b = b; else dk_push(&M, a, b); }
    for (long i = 0; i < M.n; i++) dk_split(pv, n, M.l[i].a, M.l[i].b, &L);
    free(M.l); DKW *W = malloc(L.n * sizeof *W);
    for (long i = 0; i < L.n; i++) { DKLine *l = &L.l[i]; l->V = dk_talk(pv, n, l->a, l->b); long a = (long)(l->a * 100) - 20, b = (long)(l->b * 100) + 20; if (a < 0) a = 0; if (b > n) b = n; double q = 0; for (long f = a; f < b; f++) q += pm[f]; q /= b > a ? b - a : 1; l->x = l->V - (q > 1e-7 ? -.691 + 10 * log10(q + 1e-12) : -90); }
    for (long i = 0; i < L.n; i++) W[i] = (DKW){ L.l[i].x, L.l[i].b - L.l[i].a }; double mid = dk_median(W, L.n);
    for (long i = 0; i < L.n; i++) W[i] = (DKW){ L.l[i].V, L.l[i].b - L.l[i].a }; double typ = dk_median(W, L.n); free(W);
    for (long i = 0; i < L.n; i++) L.l[i].x = dk_dip(S.follow ? L.l[i].x : mid, S.amount);
    double *D = NULL, (*B)[2] = NULL; int steady = !S.follow && ns > 0;
    if (steady) {                                          // one steady depth per song: every song ends up equally far under the typical voice
        D = calloc(ns, sizeof(double)); B = calloc(ns, sizeof *B); char *tk = calloc(n, 1); for (long i = 0; i < L.n; i++) for (long f = (long)(L.l[i].a * 100); f < n && f < (long)(L.l[i].b * 100); f++) tk[f] = 1;
        for (long i = 0; i < ns; i++) { double a = songs[i][0], b = songs[i][1], a2 = a, b2 = b; for (long j = 0; j < i; j++) if (songs[j][1] < b && songs[j][1] > a2) a2 = songs[j][1]; for (long j = i + 1; j < ns; j++) if (songs[j][0] > a && songs[j][0] < b2) b2 = songs[j][0];
            double qt = 0, qa = 0; long ct = 0, ca = 0; for (long f = (long)(a2 * 100); f < n && f < (long)(b2 * 100); f++) { if (f < 0) continue; qa += pm[f]; ca++; if (tk[f]) { qt += pm[f]; ct++; } }
            double q = ct > 200 ? qt / ct : ca ? qa / ca : 0; D[i] = q > 1e-7 ? dk_dip(typ - (-.691 + 10 * log10(q + 1e-12)), S.amount) : 0; }
        for (long i = 0; i + 1 < ns; i++) { double x1 = songs[i][1], y0 = songs[i+1][0]; B[i][0] = x1 > y0 ? fmax(y0, x1 - 3) : x1 - .5; B[i][1] = fmax(x1, y0 + .5); }      // the change happens inside the crossfade
        free(tk);
    }
    DKKeys K = {0}; double br = fmax(S.bridge, S.down + S.up + .35);
    for (long i = 0, j; i < L.n; i = j) {                  // phrases: held through pauses shorter than Bridge Pauses
        for (j = i + 1; j < L.n && L.l[j].a - L.l[j-1].b < br; j++);
        double s = L.l[i].a - .06, t0 = fmax(0, s - S.down), e = L.l[j-1].b + .15;
        if (steady) {
            double last = 0; if (s <= .02) dk_key(&K, 0, dk_depth(0, B, D, ns)); else for (int q = 0; q < 7; q++) { double u = q / 6.0, t = t0 + (s - t0) * u; dk_key(&K, t, dk_s(u) * dk_depth(t, B, D, ns)); last = t; }
            for (long q = 0; q + 1 < ns; q++) for (int h = 0; h < 7; h++) { double t = B[q][0] + (B[q][1] - B[q][0]) * h / 6.0; if (t > last && t < e) { dk_key(&K, t, dk_depth(t, B, D, ns)); last = t; } }
            for (int q = 0; q < 7; q++) { double u = q / 6.0, t = e + S.up * u; dk_key(&K, t, (1 - dk_s(u)) * dk_depth(t, B, D, ns)); }
            continue; }
        long m = j - i, nr = 0; long (*R)[2] = malloc(m * sizeof *R); double *g = malloc(m * sizeof(double)); R[0][0] = R[0][1] = 0; g[0] = L.l[i].x; nr = 1;
        for (long q = 1; q < m; q++) { double lo = 1e9, hi = -1e9; for (long h = R[nr-1][0]; h <= q; h++) { double x = L.l[i+h].x; if (x < lo) lo = x; if (x > hi) hi = x; }      // small differences keep one level, the deeper one
            if (hi - lo < 4) { R[nr-1][1] = q; g[nr-1] = lo; } else { R[nr][0] = R[nr][1] = q; g[nr++] = L.l[i+q].x; } }
        if (s <= .02) dk_key(&K, 0, g[0]); else dk_ramp(&K, t0, s, 0, g[0]);
        for (long q = 0; q + 1 < nr; q++) { double en = L.l[i+R[q][1]].b, st = L.l[i+R[q+1][0]].a; if (g[q+1] < g[q]) dk_ramp(&K, st - .63, st - .03, g[q], g[q+1]); else dk_ramp(&K, en + .05, en + .65, g[q], g[q+1]); }
        dk_ramp(&K, e, e + S.up, g[nr-1], 0); free(R); free(g);
    }
    free(D); free(B); free(L.l); if (lowest) for (long i = 0; i < K.n; i++) *lowest = fmin(*lowest, 20 * log10(K.k[i].g)); *out = K.k; return K.n;
}
