// RoleBusDuck (2026-12-26): automatic ducking of a role mix under another role (design: ../ducking/DESIGN.md). #included in RoleBus.m.
//   Settings per ducked bus in the store's "ui" dict: duck = { uid: { on, under, amount, down, up, bridge, follow, refT, refU, stamp, res } }
//   The dips themselves = Final Cut's own hidden ducking curve on the mix's stack (audioDuckingChannel): apart from Volume, after the effects,
//   saved with the clip / the hidden bus, heard in playback and export. Section in the Audio inspector: RoleBusDuckUI.m.
// How: both busses are read in the background through FCP's export helper (nothing is played), kept as 10 ms frames, and only what an edit
// touched is read again. Volume lines of the two mixes are taken out of what is read, so moving a fader never changes the dips; refT / refU =
// the usual fader position at the moment ducking was turned on or the wand was pressed.
#import <SoundAnalysis/SoundAnalysis.h>
#import <AVFAudio/AVFAudio.h>
__asm__(".linker_option \"-framework\", \"SoundAnalysis\""); __asm__(".linker_option \"-framework\", \"AVFAudio\"");      // no extra flag needed wherever this is built
#include "RoleBusDuckDSP.m"
static NSArray *rbk_keyList(id ch) {      // -> @[ @[seconds, linear] ]
    NSMutableArray *o = [NSMutableArray array]; if (!ch) return o; CMTime t = kCMTimeZero; double v = 0; int n = 0;
    BOOL ok = ((BOOL(*)(id,SEL,CMTime*,double*))objc_msgSend)(ch, SEL_("getFirstKeyframeTime:curveDoubleValue:"), &t, &v);
    while (ok && n++ < 20000) { [o addObject:@[@(CMTimeGetSeconds(t)), @(v)]]; CMTime a = t; ok = ((BOOL(*)(id,SEL,CMTime,CMTime*,double*))objc_msgSend)(ch, SEL_("getKeyframeAfterTime:time:curveDoubleValue:"), a, &t, &v); }
    return o; }
static uint64_t rbk_fnv(const void *p, size_t n, uint64_t h) { const uint8_t *b = p; for (size_t i = 0; i < n; i++) { h ^= b[i]; h *= 1099511628211ULL; } return h; }
static uint64_t rbk_fnvs(NSString *s, uint64_t h) { const char *c = s.UTF8String ?: ""; return rbk_fnv(c, strlen(c), h); }
#define RBK_H0 1469598103934665603ULL
static uint64_t rbk_curveHash(id st) { uint64_t h = RBK_H0; for (NSArray *k in rbk_keyList(msg0(st, "audioDuckingChannel"))) { long v[2] = { lround([k[0] doubleValue] * 1000), lround([k[1] doubleValue] * 10000) }; h = rbk_fnv(v, sizeof v, h); } return h; }
static void rbk_writeCurve(id st, NSArray *keys) {
    if (!st) return;
    if (!keys.count) { if (msg0(st, "audioDuckingChannel")) ((void(*)(id,SEL))objc_msgSend)(st, SEL_("releaseAudioDuckingChannel")); return; }
    id ch = msg0(st, "demandAudioDuckingChannel"); if (!ch) { rb_log(@"duck: this stack has no ducking curve"); return; }
    ((void(*)(id,SEL))objc_msgSend)(ch, SEL_("reset"));
    for (NSArray *k in keys) ((void(*)(id,SEL,double,CMTime,unsigned))objc_msgSend)(ch, SEL_("setCurveDoubleValue:atTime:options:"), fmin(1, fmax(0, [k[1] doubleValue])), CMTimeMake(llround([k[0] doubleValue] * 48000), 48000), 1u);
    ((void(*)(id,SEL,int))objc_msgSend)(ch, SEL_("setCurveInterpolation:"), 1);      // default 0 = steps
}
// ---------- settings ----------
static NSString *rbk_key(void) { id r = rbm_root(); return r ? seqKeyOf(r) : nil; }
static NSDictionary *rbk_all(NSString *key) { id d = key ? rbui_state(key)[@"duck"] : nil; return [d isKindOfClass:[NSDictionary class]] ? d : @{}; }
static void rbk_put(NSString *key, NSString *uid, NSDictionary *d) {
    if (!key || !uid) return; NSMutableDictionary *m = [rbk_all(key) mutableCopy]; if (d) m[uid] = [d copy]; else [m removeObjectForKey:uid];
    if (m.count) rbui_state(key)[@"duck"] = m; else [rbui_state(key) removeObjectForKey:@"duck"]; rbui_save(key); }
static BOOL rbk_canDuck(id root, NSString *uid) {      // every role / subrole mix except Master Mix and the Dialogue role's
    if (!root || !uid || [uid isEqual:kMasterUID]) return NO; NSString *main = rbm_parentOf(root, uid) ?: uid;
    for (NSDictionary *r in rbm_roleList(root)) if ([r[@"uuid"] isEqual:main]) return !rbsm_isDialogueMain(r[@"role"]);
    return NO; }
// what this mix may duck under: @[ @{uuid, name, sub} ], Dialogue first. Never itself, never a role that ducks under it.
static NSArray *rbk_choices(id root, NSString *uid) {
    NSString *main = rbm_parentOf(root, uid) ?: uid; NSDictionary *all = rbk_all(seqKeyOf(root)); NSMutableArray *o = [NSMutableArray array];
    for (int pass = 0; pass < 2; pass++) for (NSDictionary *r in rbm_roleList(root)) {
        if (rbsm_isDialogueMain(r[@"role"]) != (pass == 0) || [r[@"uuid"] isEqual:main]) continue;
        NSArray *subs = rbm_subList(root, r[@"uuid"]); BOOL loop = NO;
        for (NSString *u in [@[r[@"uuid"]] arrayByAddingObjectsFromArray:[subs valueForKey:@"uuid"]]) { NSString *un = all[u][@"under"]; if ([all[u][@"on"] boolValue] && un && [(rbm_parentOf(root, un) ?: un) isEqual:main]) loop = YES; }
        if (loop) continue;
        [o addObject:@{ @"uuid": r[@"uuid"], @"name": r[@"name"], @"sub": @NO }];
        if (subs.count > 1) for (NSDictionary *s in subs) [o addObject:@{ @"uuid": s[@"uuid"], @"name": s[@"name"], @"sub": @YES }];
    }
    return o; }
static NSDictionary *rbk_get(id root, NSString *uid) {
    NSMutableDictionary *d = [@{ @"on": @NO, @"amount": @.4, @"down": @.8, @"up": @1.2, @"bridge": @3.0, @"follow": @NO, @"refT": @0, @"refU": @0 } mutableCopy];
    NSDictionary *s = rbk_all(seqKeyOf(root))[uid]; if ([s isKindOfClass:[NSDictionary class]]) [d addEntriesFromDictionary:s];
    if (!d[@"under"]) { NSArray *c = rbk_choices(root, uid); if (c.count) d[@"under"] = c[0][@"uuid"]; }
    return d; }
// ---------- what the dips depend on ----------
static NSArray *rbk_chain(id root, NSString *uid) { NSString *p = rbm_parentOf(root, uid); return p ? @[uid, p] : @[uid]; }
static BOOL rbk_mixOn(id root, NSString *u) { id c = rbm_clipFor(root, u); if (c) return clipOn(c); return entryOn(savedBusses(seqKeyOf(root), seqNameOf(root))[u]); }
static uint64_t rbk_fxHash(id root, NSString *uid) {      // effects of the bus and the one above it; for a role also its subrole mixes incl. their levels
    __block uint64_t h = RBK_H0;
    void (^fx)(NSString *) = ^(NSString *u) { for (id f in [msg0(rbm_stack(root, u, NO, NULL), "effects") copy]) { h = rbk_fnvs(str(msg0(f, "effectID")), h); BOOL on = rbf_fxOn(f); h = rbk_fnv(&on, 1, h); id cs = nil; @try { cs = msg0(msg0(f, "channelFolder"), "channelState"); } @catch (id x) {} if ([cs isKindOfClass:[NSData class]]) h = rbk_fnv([cs bytes], [cs length], h); } };
    for (NSString *u in rbk_chain(root, uid)) fx(u);
    if (!rbm_parentOf(root, uid)) for (NSDictionary *s in rbm_subList(root, uid)) { NSString *u = s[@"uuid"]; id st = rbm_stack(root, u, NO, NULL); BOOL on = rbk_mixOn(root, u); if (!st && on) continue; if (on && !stackActive(st)) continue; h = rbk_fnvs(u, h); h = rbk_fnv(&on, 1, h); fx(u); h = rbk_fnvs([NSString stringWithFormat:@"%.3f %@", rbm_levelAt(st, 0), rbm_keysStr(st)], h); uint64_t c = rbk_curveHash(st); h = rbk_fnv(&c, 8, h); }
    return h; }
static double rbk_start(id root) { CMTimeRange r = ((CMTimeRange(*)(id,SEL))objc_msgSend)(root, SEL_("clippedRangeInGlobalSpace")); double s = CMTimeGetSeconds(r.start); return isfinite(s) ? s : 0; }
// the clips heard on a bus: @[ @{a, b, z, h, name} ], seconds from the project start; z = where the start of its source would be
static NSArray *rbk_items(id root, NSString *uid, double start) {
    BOOL sub = rbm_parentOf(root, uid) != nil; NSMutableArray *all = [NSMutableArray array], *o = [NSMutableArray array]; id spine = msg0(root, "containedItems"); if ([spine isKindOfClass:[NSArray class]]) [all addObjectsFromArray:[spine copy]];
    for (id p in [@[root] arrayByAddingObjectsFromArray:[all copy]]) for (id a in [msg0(p, "anchoredItems") copy]) [all addObject:a];
    SEL ms = SEL_("audioMD5:"), rs = SEL_("clippedRangeInGlobalSpace");
    for (id it in all) {
        if (isBusClip(it) || ![it respondsToSelector:ms] || ![it respondsToSelector:rs]) continue;
        BOOL hit = NO; for (id r in [msg0(it, "roles") copy]) if (rbRoleInBus(r, uid, sub)) { hit = YES; break; } if (!hit) continue;
        CMTimeRange r = ((CMTimeRange(*)(id,SEL))objc_msgSend)(it, rs); double a = CMTimeGetSeconds(r.start) - start, d = CMTimeGetSeconds(r.duration); if (!isfinite(a) || !isfinite(d) || d <= 0 || d > 86400) continue;
        RBMD5 m[2]; m[0] = ((RBMD5(*)(id,SEL,int))objc_msgSend)(it, ms, 0x50); m[1] = ((RBMD5(*)(id,SEL,int))objc_msgSend)(it, ms, 0); BOOL on = clipOn(it); uint64_t h = rbk_fnv(&on, 1, rbk_fnv(m, sizeof m, RBK_H0));
        double in = 0; if ([it respondsToSelector:SEL_("clippedRange")]) { in = CMTimeGetSeconds(((CMTimeRange(*)(id,SEL))objc_msgSend)(it, SEL_("clippedRange")).start); if (!isfinite(in)) in = 0; }      // FCP's fingerprint of a clip leaves out where it starts in its source
        [o addObject:@{ @"a": @(a), @"b": @(a + d), @"z": @(a - in), @"h": [NSString stringWithFormat:@"%016llx", h], @"name": str(msg0(it, "displayName")) ?: @"" }]; }
    [o sortUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { NSComparisonResult c = [x[@"a"] compare:y[@"a"]]; return c ?: [x[@"h"] compare:y[@"h"]]; }];
    return o; }
static uint64_t rbk_itemsHash(NSArray *it) { uint64_t h = RBK_H0; for (NSDictionary *d in it) { long v[3] = { lround([d[@"a"] doubleValue] * 1000), lround([d[@"b"] doubleValue] * 1000), lround([d[@"z"] doubleValue] * 1000) }; h = rbk_fnv(v, sizeof v, h); h = rbk_fnvs(d[@"h"], h); } return h; }
// songs of a bus: @[ @[start, end] ]: neighbours with the same name and layers that play together are one song
static void rbk_songWalk(id it, NSString *uid, BOOL sub, double start, int depth, NSMutableArray *o) {
    if (depth > 4 || isBusClip(it)) return; BOOL hit = NO; for (id r in [msg0(it, "roles") copy]) if (rbRoleInBus(r, uid, sub)) { hit = YES; break; }
    id ci = msg0(it, "containedItems"); NSArray *in = [ci isKindOfClass:[NSArray class]] ? [ci copy] : nil;
    if (depth && hit && in.count < 2 && [it respondsToSelector:SEL_("clippedRangeInGlobalSpace")]) { CMTimeRange r = ((CMTimeRange(*)(id,SEL))objc_msgSend)(it, SEL_("clippedRangeInGlobalSpace")); double a = CMTimeGetSeconds(r.start) - start, d = CMTimeGetSeconds(r.duration); if (isfinite(a) && d > 0 && d < 86400) [o addObject:[@[@(a), @(a + d), str(msg0(it, "displayName")) ?: @""] mutableCopy]]; }
    for (id x in [msg0(it, "anchoredItems") copy]) rbk_songWalk(x, uid, sub, start, depth + 1, o);
    if (!depth || in.count > 1) for (id x in in) rbk_songWalk(x, uid, sub, start, depth + 1, o); }
static NSArray *rbk_songs(id root, NSString *uid, double start) {
    NSMutableArray *l = [NSMutableArray array], *o = [NSMutableArray array]; rbk_songWalk(root, uid, rbm_parentOf(root, uid) != nil, start, 0, l);
    [l sortUsingComparator:^NSComparisonResult(NSArray *x, NSArray *y) { return [x[0] compare:y[0]]; }];
    for (NSMutableArray *s in l) { NSMutableArray *p = o.lastObject; double a = [s[0] doubleValue], b = [s[1] doubleValue], pa = [p[0] doubleValue], pb = [p[1] doubleValue];
        BOOL same = p && ([p[2] isEqual:s[2]] ? a - pb < 2 : (pb - a > .5 * fmin(b - a, pb - pa) || (b - a < 5 && a - pb < 2)));      // same name, layers, or a short effect right behind
        if (same) p[1] = @(fmax(b, pb)); else [o addObject:s]; }
    return o; }
static NSString *rbk_gainKey(id root, NSString *uid) { NSMutableString *s = [NSMutableString string]; for (NSString *u in rbk_chain(root, uid)) { id st = rbm_stack(root, u, NO, NULL); [s appendFormat:@"%.5f %@ %llx %d;", rbm_levelAt(st, 0), rbm_keysStr(st), rbk_curveHash(st), stackActive(st)]; } return s; }
// linear gain per 10 ms that the mixes' own Volume and ducking curves put on what is read (nil = none)
static NSData *rbk_gain(id root, NSString *uid, double start, long n, BOOL ducking) {
    NSMutableData *d = nil; float *g = NULL;
    for (NSString *u in rbk_chain(root, uid)) { id st = rbm_stack(root, u, NO, NULL); if (!st || !stackActive(st)) continue;
        if (!d) { d = [NSMutableData dataWithLength:(n + 2) * sizeof(float)]; g = d.mutableBytes; for (long f = 0; f < n + 2; f++) g[f] = 1; }
        if (rbm_keyCount(st) < 1) { float c = (float)rbm_levelAt(st, 0); for (long f = 0; f < n + 2; f++) g[f] *= c; }
        else { id ch = rbm_levelCh(st); SEL s = SEL_("curveDoubleValueAtTime:"); double (*at)(id,SEL,CMTime) = (double(*)(id,SEL,CMTime))[ch methodForSelector:s]; double p = at(ch, s, rbm_t(start));
            for (long f = 0; f < n + 2; f += 2) { double q = at(ch, s, CMTimeMakeWithSeconds(start + (f + 2) / DK_FPS, 24000)); if (!isfinite(q)) q = 1; g[f] *= p; if (f + 1 < n + 2) g[f+1] *= (p + q) / 2; p = q; } }
        if (!ducking) continue; NSArray *k = rbk_keyList(msg0(st, "audioDuckingChannel")); NSUInteger i = 0;
        if (k.count) for (long f = 0; f < n + 2; f++) { double t = start + f / DK_FPS; while (i < k.count && [k[i][0] doubleValue] <= t) i++; double v; if (!i) v = [k[0][1] doubleValue]; else if (i == k.count) v = [k[i-1][1] doubleValue]; else { double t0 = [k[i-1][0] doubleValue], t1 = [k[i][0] doubleValue], v0 = [k[i-1][1] doubleValue]; v = v0 + ([k[i][1] doubleValue] - v0) * (t - t0) / (t1 - t0); } g[f] *= v; } }
    return d; }
static double rbk_ref(id root, NSString *uid, double start, long n) {      // the usual position of the fader(s) over this bus, dB
    NSData *d = rbk_gain(root, uid, start, n, NO); if (!d || n < 1) return 0; long m = 0; float *t = malloc((n / 50 + 1) * sizeof(float)); const float *g = d.bytes; for (long f = 0; f < n; f += 50) t[m++] = g[f]; double v = dk_pct(t, m, 50); free(t);
    return fmin(24, fmax(-40, 20 * log10(v > 1e-4 ? v : 1e-4))); }
// ---------- what was read: per bus { n, items, fx, voice, e k v s have, seg } ----------
static NSMutableDictionary *gDKBus; static NSString *rbk_ck(NSString *key, NSString *uid) { return [NSString stringWithFormat:@"%@|%@", key, uid]; }
static NSString *rbk_file(NSString *ck) { NSString *d = [NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject stringByAppendingPathComponent:@"RolesBasedMixer/Ducking"]; return [d stringByAppendingPathComponent:[NSString stringWithFormat:@"%016llx.plist", rbk_fnvs(ck, RBK_H0)]]; }
static NSMutableDictionary *rbk_cached(NSString *ck) {
    if (!gDKBus) gDKBus = [NSMutableDictionary dictionary]; id c = gDKBus[ck]; if (c) return c == [NSNull null] ? nil : c;
    NSDictionary *f = [NSDictionary dictionaryWithContentsOfFile:rbk_file(ck)]; long n = [f[@"n"] longValue]; BOOL ok = [f[@"ck"] isEqual:ck] && [f[@"v2"] intValue] == 3 && n > 0 && [f[@"k"] length] == n * 4 && [f[@"have"] length] == n && (![f[@"voice"] boolValue] || ([f[@"e"] length] == n * 4 && [f[@"v"] length] == n && [f[@"s"] length] == n));
    gDKBus[ck] = ok ? [f mutableCopy] : (id)[NSNull null]; return ok ? gDKBus[ck] : nil; }
static void rbk_keep(NSString *ck, NSMutableDictionary *b) {
    gDKBus[ck] = b; NSDictionary *f = [b copy]; dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{ NSString *p = rbk_file(ck), *dir = p.stringByDeletingLastPathComponent; NSFileManager *fm = [NSFileManager defaultManager]; [fm createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
        for (NSString *x in [fm contentsOfDirectoryAtPath:dir error:nil]) { NSString *q = [dir stringByAppendingPathComponent:x]; NSDate *m = [fm attributesOfItemAtPath:q error:nil].fileModificationDate; if ([x hasSuffix:@".plist"] && m && -m.timeIntervalSinceNow > 60 * 86400) [fm removeItemAtPath:q error:nil]; }      // our own reads, not used for two months
        NSMutableDictionary *g = [f mutableCopy]; g[@"ck"] = ck; g[@"v2"] = @3; [[NSPropertyListSerialization dataWithPropertyList:g format:NSPropertyListBinaryFormat_v1_0 options:0 error:nil] writeToFile:p atomically:YES]; }); }
// stretches where the same clips play: [a, b, "h h h", z of each]
static NSArray *rbk_stretches(NSArray *items) {
    NSMutableSet *e = [NSMutableSet set]; for (NSDictionary *d in items) { [e addObject:d[@"a"]]; [e addObject:d[@"b"]]; } NSArray *t = [e.allObjects sortedArrayUsingSelector:@selector(compare:)]; NSMutableArray *o = [NSMutableArray array], *live = [NSMutableArray array]; NSUInteger i = 0;
    for (NSUInteger j = 0; j + 1 < t.count; j++) { double a = [t[j] doubleValue], b = [t[j+1] doubleValue]; while (i < items.count && [items[i][@"a"] doubleValue] <= a + 1e-6) [live addObject:items[i++]];
        [live filterUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSDictionary *d, id x) { return [d[@"b"] doubleValue] > a + 1e-6; }]]; if (!live.count || b - a < 1e-6) continue;
        NSArray *s = [live sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *x, NSDictionary *y) { NSComparisonResult c = [x[@"h"] compare:y[@"h"]]; return c ?: [x[@"z"] compare:y[@"z"]]; }];
        [o addObject:@[@(a), @(b), [[s valueForKey:@"h"] componentsJoinedByString:@" "], [s valueForKey:@"z"]]]; }
    return o; }
// a fresh table for the bus as it is now, filled with everything the old one already knows (moved clips included)
static NSMutableDictionary *rbk_table(NSDictionary *old, NSArray *items, uint64_t fx, long n, BOOL voice) {
    NSMutableDictionary *b = [@{ @"n": @(n), @"items": items, @"fx": [NSString stringWithFormat:@"%016llx", fx] } mutableCopy]; voice = voice || [old[@"voice"] boolValue]; b[@"voice"] = @(voice);
    if (old && [old[@"n"] longValue] == n && [old[@"fx"] isEqual:b[@"fx"]] && (!voice || [old[@"voice"] boolValue]) && [old[@"items"] isEqual:items]) return (NSMutableDictionary *)old;
    NSMutableData *K = [NSMutableData dataWithLength:n * 4], *H = [NSMutableData dataWithLength:n], *E = voice ? [NSMutableData dataWithLength:n * 4] : nil, *V = voice ? [NSMutableData dataWithLength:n] : nil, *S = voice ? [NSMutableData dataWithLength:n] : nil;
    b[@"k"] = K; b[@"have"] = H; if (voice) { b[@"e"] = E; b[@"v"] = V; b[@"s"] = S; float *e = E.mutableBytes; for (long f = 0; f < n; f++) e[f] = -120; }
    if (!old || ![old[@"fx"] isEqual:b[@"fx"]] || (voice && ![old[@"voice"] boolValue])) return b;
    unsigned char *have = H.mutableBytes; const unsigned char *oh = [old[@"have"] bytes]; long on = [old[@"n"] longValue]; memset(have, 1, n);      // no clip = silence, known
    NSMutableDictionary *by = [NSMutableDictionary dictionary]; for (NSArray *s in rbk_stretches(old[@"items"])) { NSMutableArray *l = by[s[2]]; if (!l) by[s[2]] = l = [NSMutableArray array]; [l addObject:s]; }
    NSArray *now = rbk_stretches(items); for (NSArray *s in now) { long a = lround([s[0] doubleValue] * 100), z = lround([s[1] doubleValue] * 100); for (long f = MAX(0, a - 5); f < MIN(n, z + 30); f++) have[f] = 0; }
    for (NSArray *s in now) for (NSArray *o in by[s[2]]) {
        double sh = [s[3][0] doubleValue] - [o[3][0] doubleValue]; BOOL ok = YES; for (NSUInteger i = 1; ok && i < [s[3] count]; i++) ok = fabs([s[3][i] doubleValue] - [o[3][i] doubleValue] - sh) < .002; if (!ok) continue;
        long d = lround(sh * 100), a = lround(fmax([s[0] doubleValue], [o[0] doubleValue] + sh) * 100), z = lround(fmin([s[1] doubleValue], [o[1] doubleValue] + sh) * 100);
        for (long f = MAX(0, a); f < z && f < n; f++) { long q = f - d; if (q < 0 || q >= on || !oh[q]) continue; have[f] = 1; ((float *)K.mutableBytes)[f] = ((const float *)[old[@"k"] bytes])[q]; if (voice) { ((float *)E.mutableBytes)[f] = ((const float *)[old[@"e"] bytes])[q]; ((char *)V.mutableBytes)[f] = ((const char *)[old[@"v"] bytes])[q]; ((char *)S.mutableBytes)[f] = ((const char *)[old[@"s"] bytes])[q]; } } }
    // frames around a clip's end (tails of effects) count as known when everything beside them is
    for (NSArray *s in now) { long a = lround([s[0] doubleValue] * 100), z = lround([s[1] doubleValue] * 100); if (z > 0 && z <= n && have[MIN(n, z) - 1]) for (long f = z; f < MIN(n, z + 30) && !have[f]; f++) have[f] = 1; if (a >= 0 && a < n && have[a]) for (long f = a - 1; f >= MAX(0, a - 5) && !have[f]; f--) have[f] = 1; }
    return b; }
static NSMutableArray *rbk_todo(NSDictionary *b) {      // @[ [f0, f1] ] on whole seconds
    NSMutableArray *o = [NSMutableArray array]; const unsigned char *h = [b[@"have"] bytes]; long n = [b[@"n"] longValue];
    for (long f = 0; f < n; f++) { if (h[f]) continue; long a = f / 100 * 100, z = f; while (z < n && !h[z]) z++; f = z; z = MIN(n, (z + 99) / 100 * 100); NSArray *l = o.lastObject; if (l && a - [l[1] longValue] < 300) { a = [l[0] longValue]; [o removeLastObject]; } [o addObject:@[@(a), @(z)]]; }
    return o; }
// ---------- reading ----------
typedef struct { long f0, f1; int bus; } RBKPiece;
typedef struct { volatile int cancel; volatile long done; long total; float *e, *k; unsigned char *v, *s, *have; long n; NSInteger rate; } RBKCtl;
static id rbk_source(id rt) { id po = ((id(*)(id,SEL,long))objc_msgSend)(objc_getClass("FFAnchoredProviderOptions"), SEL_("optionsWithEffectCount:"), 0); id p = (__bridge_transfer id)((void *(*)(id,SEL,id))objc_msgSend)(rt, SEL_("newSkimmableProviderWithOptions:"), po); return msg0(p, "firstAudioSource"); }
static double rbk_total(id root) { id s = rbk_source(root); if (!s) return 0; CMTimeRange r = ((CMTimeRange(*)(id,SEL))objc_msgSend)(s, SEL_("timeRange")); double d = CMTimeGetSeconds(r.duration); return isfinite(d) ? d : 0; }
static const void *kRBKBlk = &kRBKBlk;
static void rbk_obsResult(id self, SEL c, id req, id res) { void (^b)(id) = objc_getAssociatedObject(self, kRBKBlk); if (b && [res isKindOfClass:[SNClassificationResult class]]) b(res); }
static void rbk_obsEnd(id self, SEL c, id req) { void (^b)(id) = objc_getAssociatedObject(self, kRBKBlk); if (b) b(nil); }
static void rbk_obsFail(id self, SEL c, id req, id err) { rb_log(@"duck: sound check failed: %@", err); rbk_obsEnd(self, c, req); }
static id rbk_observer(void (^b)(id)) {
    static Class k; static dispatch_once_t o; dispatch_once(&o, ^{ NSString *n = rb_uniq(@"RBDuckObs"); k = objc_allocateClassPair([NSObject class], n.UTF8String, 0); class_addMethod(k, @selector(request:didProduceResult:), (IMP)rbk_obsResult, "v@:@@"); class_addMethod(k, @selector(requestDidComplete:), (IMP)rbk_obsEnd, "v@:@"); class_addMethod(k, @selector(request:didFailWithError:), (IMP)rbk_obsFail, "v@:@@"); Protocol *p = objc_getProtocol("SNResultsObserving"); if (p) class_addProtocol(k, p); objc_registerClassPair(k); });
    id x = [k new]; objc_setAssociatedObject(x, kRBKBlk, b, OBJC_ASSOCIATION_COPY); return x; }
static BOOL rbk_readPiece(RBKPiece p, id root, NSSet *roles, NSData *gain, RBKCtl *C, double total) {
    __block id h = nil; dispatch_sync(dispatch_get_main_queue(), ^{ @try { id src = rbk_source(root); if (!src || C->cancel) return;
        AudioStreamBasicDescription f = {48000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0}; AudioChannelLayout cl = {0}; cl.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo;
        h = [objc_getClass("FFAudioRenderHelper") alloc]; h = ((id(*)(id,SEL,id,void*,void*,unsigned long,CMTime,id,BOOL))objc_msgSend)(h, SEL_("initWithSource:outputFormat:channelLayout:layoutSize:startOffset:roles:useTimelinePlayback:"), src, &f, &cl, sizeof cl, kCMTimeZero, roles, NO); } @catch (id x) { rb_log(@"duck: reader exception %@", x); h = nil; } });
    if (!h) return NO;
    const long PAD = 48000, B = 1000; float *w = calloc((2 * PAD + B * DK_HOP) * 2, sizeof(float)); long end = (long)(total * 48000), fill = 0, pos = p.f0 * DK_HOP - PAD, fails = 0; const float *g = gain.bytes; SEL rs = SEL_("newSampleBufferAtFrame:count:");
    CMSampleBufferRef (*rd)(id,SEL,long,unsigned) = (CMSampleBufferRef(*)(id,SEL,long,unsigned))objc_msgSend;
    for (long q = pos - 2 * PAD; q < pos; q += PAD) if (q >= 0 && !C->cancel) { CMSampleBufferRef sb = rd(h, rs, q, (unsigned)PAD); if (sb) CFRelease(sb); }      // let compressors settle
    // always straight on, never back: after a jump back Final Cut reconnects the role's bus and leaves out the subrole mixes under it (found 2026-12-26)
    unsigned char *sure = p.bus == 0 ? C->s : NULL; SNAudioStreamAnalyzer *an = nil; AVAudioFormat *mf = nil; dispatch_semaphore_t fin = dispatch_semaphore_create(0); id ob = nil;
    if (sure) @try { mf = [[AVAudioFormat alloc] initWithCommonFormat:AVAudioPCMFormatFloat32 sampleRate:48000 channels:1 interleaved:NO]; an = [[SNAudioStreamAnalyzer alloc] initWithFormat:mf]; NSError *er = nil; SNClassifySoundRequest *rq = [[SNClassifySoundRequest alloc] initWithClassifierIdentifier:SNClassifierIdentifierVersion1 error:&er];
        rq.windowDuration = CMTimeMakeWithSeconds(.5, 48000); rq.overlapFactor = .5; memset(sure + p.f0, 0, p.f1 - p.f0);
        ob = rbk_observer(^(SNClassificationResult *r) { if (!r) { dispatch_semaphore_signal(fin); return; } double c = [r classificationForIdentifier:@"speech"].confidence; int q = (int)(c * 254); long a = lround(CMTimeGetSeconds(r.timeRange.start) * 100), z = a + lround(CMTimeGetSeconds(r.timeRange.duration) * 100); for (long f = MAX(p.f0, a); f < z && f < p.f1; f++) if (q > sure[f]) sure[f] = (unsigned char)q; });
        if (!rq || ![an addRequest:rq withObserver:ob error:&er]) { rb_log(@"duck: no sound check (%@)", er); an = nil; } } @catch (id x) { rb_log(@"duck: sound check exception %@", x); an = nil; }
    if (sure && !an) memset(sure + p.f0, 255, p.f1 - p.f0);
    BOOL ok = YES;
    for (long f = p.f0; f < p.f1 && ok; f += B) { @autoreleasepool {
        long c = MIN(B, p.f1 - f), need = 2 * PAD + c * DK_HOP;
        while (fill < need) { long at = pos + fill, m = MIN(PAD, need - fill); m = PAD - (((at % PAD) + PAD) % PAD) < m ? PAD - (((at % PAD) + PAD) % PAD) : m; if (C->cancel) { ok = NO; break; } float *o = w + 2 * fill; memset(o, 0, m * 8);
            if (at >= 0 && at < end) { CMSampleBufferRef sb = rd(h, rs, at, (unsigned)MIN(m, end - at)); if (!sb) fails++; else { CMBlockBufferRef bb = CMSampleBufferGetDataBuffer(sb); char *d = NULL; size_t len = 0; if (bb && CMBlockBufferGetDataPointer(bb, 0, NULL, &len, &d) == noErr && d) memcpy(o, d, MIN((long)len, m * 8)); CFRelease(sb); }
                if (g) for (long i = 0; i < m; i++) { double x = (at + i) / (double)DK_HOP; long j = (long)x; if (j > C->n) j = C->n; double y = g[j] + (g[j+1] - g[j]) * (x - j), z = y > .003 ? 1 / y : 0; o[2*i] *= z; o[2*i+1] *= z; }      // take the faders out again; below -50 dB = muted
                if (an) { AVAudioPCMBuffer *pb = [[AVAudioPCMBuffer alloc] initWithPCMFormat:mf frameCapacity:(AVAudioFrameCount)m]; pb.frameLength = (AVAudioFrameCount)m; float *x = pb.floatChannelData[0]; for (long i = 0; i < m; i++) x[i] = .5f * (o[2*i] + o[2*i+1]); [an analyzeAudioBuffer:pb atAudioFramePosition:at]; } }
            fill += m; }
        if (!ok) break; dk_features(w, PAD, c, p.bus == 0 ? C->e + f : NULL, C->k + f, p.bus == 0 ? C->v + f : NULL);
        long used = c * DK_HOP; memmove(w, w + 2 * used, (fill - used) * 8); fill -= used; pos += used; __sync_fetch_and_add(&C->done, c); } }
    if (an) { if (ok) { [an completeAnalysis]; dispatch_semaphore_wait(fin, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)); } [an removeAllRequests]; }
    free(w); if (fails) rb_log(@"duck: %ld second(s) could not be read", fails); if (ok) memset(C->have + p.f0, 1, p.f1 - p.f0); return ok; }
// ---------- jobs ----------
static NSMutableDictionary *gDKState;      // uid -> what the inspector says
static NSMutableDictionary *gDKJob;        // the one read that is running { key, uid, under, ctl, sigs }
static NSMutableDictionary *gDKSeen;       // uid -> { gen, sig, since }
static NSString *gDKNote = @"-"; static double gDKLast[4];
static void rbku_refresh(NSString *uid);      // RoleBusDuckUI.m
static void rbk_say(NSString *uid, NSString *t) { if (!gDKState) gDKState = [NSMutableDictionary dictionary]; if ([gDKState[uid] isEqual:t]) return; gDKState[uid] = t; rbku_refresh(uid); }
static NSString *rbk_resText(NSString *r) { return [r isEqual:@"none"] ? @"No Speech Found" : [r isEqual:@"low"] ? @"Already Low Enough" : [r isEqual:@"empty"] ? @"Nothing to Duck" : @"Up to Date"; }
static NSString *rbk_status(id root, NSString *uid) { NSDictionary *d = rbk_get(root, uid); if (![d[@"on"] boolValue]) return @"Off"; return gDKState[uid] ?: d[@"stamp"] ? gDKState[uid] ?: rbk_resText(d[@"res"]) : @"Waiting"; }
static NSString *rbk_blocked(id root, NSString *t, NSString *u) {      // muted: reading now would give silence, so wait (solo does not change what is read)
    for (NSString *x in [rbk_chain(root, u) arrayByAddingObjectsFromArray:rbk_chain(root, t)]) if (!rbk_mixOn(root, x)) return @"Waiting: Mix Is Off"; return nil; }
typedef struct { double start, total; long n; } RBKSpan;
static uint64_t rbk_sig(NSArray *iu, NSArray *it, uint64_t fu, uint64_t ft, RBKSpan sp) { uint64_t v[6] = { rbk_itemsHash(iu), rbk_itemsHash(it), fu, ft, (uint64_t)lround(sp.start * 1000), (uint64_t)sp.n }; return rbk_fnv(v, sizeof v, RBK_H0); }
static uint64_t rbk_sigNow(id root, NSString *uid, NSDictionary *d, NSArray **iu, NSArray **it, uint64_t *fu, uint64_t *ft, RBKSpan *sp) {
    RBKSpan s = { rbk_start(root), rbk_total(root), 0 }; s.n = (long)ceil(s.total * 100 - 1e-6); NSArray *a = rbk_items(root, d[@"under"], s.start), *b = rbk_items(root, uid, s.start); uint64_t x = rbk_fxHash(root, d[@"under"]), y = rbk_fxHash(root, uid);
    if (iu) *iu = a; if (it) *it = b; if (fu) *fu = x; if (ft) *ft = y; if (sp) *sp = s; return rbk_sig(a, b, x, y, s); }
static NSString *rbk_stamp(uint64_t sig, NSDictionary *d, uint64_t curve) { return [NSString stringWithFormat:@"%016llx %@ %.4f %.3f %.3f %.3f %d %.2f %.2f %016llx", sig, d[@"under"], [d[@"amount"] doubleValue], [d[@"down"] doubleValue], [d[@"up"] doubleValue], [d[@"bridge"] doubleValue], [d[@"follow"] boolValue], [d[@"refT"] doubleValue], [d[@"refU"] doubleValue], curve]; }
static NSData *rbk_speechOf(NSMutableDictionary *b) {      // kept with the table
    if (b[@"seg"]) return b[@"seg"]; DKSeg *s = NULL; long n = [b[@"n"] longValue], m = dk_speech([b[@"e"] bytes], [b[@"v"] bytes], [b[@"s"] bytes], n, &s); NSData *d = [NSData dataWithBytes:s length:m * sizeof(DKSeg)]; free(s); b[@"seg"] = d; return d; }
// both tables are complete: work out the curve and put it on the mix
static void rbk_apply(id root, NSString *key, NSString *uid, NSDictionary *d, NSMutableDictionary *bu, NSMutableDictionary *bt, uint64_t sig, RBKSpan sp) {
    double t0 = CACurrentMediaTime(); NSData *sg = rbk_speechOf(bu); long n = MIN(sp.n, MIN([bu[@"n"] longValue], [bt[@"n"] longValue])), ns = (long)(sg.length / sizeof(DKSeg)); if (n < 1) return;
    double *pv = malloc(n * 8), *pm = malloc(n * 8), gu = pow(10, [d[@"refU"] doubleValue] / 10), gt = pow(10, [d[@"refT"] doubleValue] / 10), mx = 0; const float *a = [bu[@"k"] bytes], *b = [bt[@"k"] bytes]; for (long f = 0; f < n; f++) { pv[f] = a[f] * gu; pm[f] = b[f] * gt; if (pm[f] > mx) mx = pm[f]; }
    NSArray *so = rbk_songs(root, uid, sp.start); long nq = so.count; double (*q)[2] = calloc(nq + 1, sizeof *q); for (long i = 0; i < nq; i++) { q[i][0] = fmax(0, [so[i][0] doubleValue]); q[i][1] = [so[i][1] doubleValue]; }
    DKSet S = { [d[@"amount"] doubleValue], [d[@"down"] doubleValue], [d[@"up"] doubleValue], [d[@"bridge"] doubleValue], [d[@"follow"] boolValue] }; DKKey *K = NULL; double low = 0; long nk = dk_duck(pv, pm, n, sg.bytes, ns, q, nq, S, &K, &low); free(pv); free(pm); free(q);
    NSString *res = mx < 1e-7 ? @"empty" : !ns ? @"none" : low > -.5 ? @"low" : @"ok"; NSMutableArray *keys = [NSMutableArray array]; if ([res isEqual:@"ok"]) for (long i = 0; i < nk; i++) [keys addObject:@[@(K[i].t + sp.start), @(K[i].g)]]; free(K);
    BOOL isClip = NO; id st = rbm_stack(root, uid, YES, &isClip); if (!st) return; uint64_t was = rbk_curveHash(st); id keep = nil;
    if (keys.count || was != RBK_H0) { keep = [rbk_keyList(msg0(st, "audioDuckingChannel")) copy]; rbk_writeCurve(st, keys); }
    uint64_t now = rbk_curveHash(st); NSMutableDictionary *m = [d mutableCopy]; m[@"stamp"] = rbk_stamp(sig, d, now); m[@"res"] = res; rbk_put(key, uid, m); rbk_say(uid, rbk_resText(res));
    gDKLast[3] = (CACurrentMediaTime() - t0) * 1000; if (was != now) { rbm_afterChange(@[uid], @"ducking"); rbf_rebaseline(uid); }
    gDKNote = [NSString stringWithFormat:@"%@ under %@: %ld speech parts, %ld song(s), %lu keys, lowest %.1f dB, %@, curve %@, %.0f ms", rbm_nameOf(root, uid), rbm_nameOf(root, d[@"under"]), ns, nq, (unsigned long)keys.count, low, res, was == now ? @"unchanged" : @"written", gDKLast[3]]; rb_log(@"duck: %@", gDKNote); }
static void rbk_run(id root, NSString *key, NSString *uid, NSDictionary *d, NSMutableDictionary *bu, NSMutableDictionary *bt, NSArray *tu, NSArray *tt, uint64_t sig, RBKSpan sp, BOOL user);
// bring one mix's dips up to date. user = asked for just now (also while playing).
static NSString *rbk_update(NSString *uid, BOOL user) {
    id root = rbm_root(); NSString *key = rbk_key(); if (!root || !key || !gEnabled || rbIsNative(key)) return @"no project"; NSDictionary *d = rbk_get(root, uid); if (![d[@"on"] boolValue] || !d[@"under"]) return @"off";
    NSArray *iu, *it; uint64_t fu, ft; RBKSpan sp; double t0 = CACurrentMediaTime(); uint64_t sig = rbk_sigNow(root, uid, d, &iu, &it, &fu, &ft, &sp); gDKLast[0] = (CACurrentMediaTime() - t0) * 1000; if (sp.n < 1) return @"empty project";
    if ([d[@"stamp"] isEqual:rbk_stamp(sig, d, rbk_curveHash(rbm_stack(root, uid, NO, NULL)))]) { rbk_say(uid, rbk_resText(d[@"res"])); return @"up to date"; }
    NSString *bl = rbk_blocked(root, uid, d[@"under"]); NSString *cu = rbk_ck(key, d[@"under"]), *ct = rbk_ck(key, uid);
    NSMutableDictionary *bu = rbk_table(rbk_cached(cu), iu, fu, sp.n, YES), *bt = rbk_table(rbk_cached(ct), it, ft, sp.n, NO); NSArray *tu = rbk_todo(bu), *tt = rbk_todo(bt); gDKLast[1] = (CACurrentMediaTime() - t0) * 1000;
    if (!tu.count && !tt.count) { if (rbm_isPlayingNow() && !user) { rbk_say(uid, @"Updates When Stopped"); return @"waiting for stop"; } if (gDKBus[cu] != bu) rbk_keep(cu, bu); if (gDKBus[ct] != bt) rbk_keep(ct, bt); rbk_apply(root, key, uid, d, bu, bt, sig, sp); return @"applied"; }
    if (bl) { rbk_say(uid, bl); return bl; }
    if (gDKJob) { RBKCtl *C = [gDKJob[@"ctl"] pointerValue]; BOOL mine = [gDKJob[@"uid"] isEqual:uid] && [gDKJob[@"key"] isEqual:key]; if (mine && [gDKJob[@"sig"] unsignedLongLongValue] == sig && !C[0].cancel) return @"reading";      // the read under way uses the settings as they are when it ends
        if (mine) { C[0].cancel = C[1].cancel = user ? 2 : 1; } rbk_say(uid, @"Waiting"); return @"another read is running"; }
    rbk_run(root, key, uid, d, bu, bt, tu, tt, sig, sp, user); return @"reading"; }
static void rbk_run(id root, NSString *key, NSString *uid, NSDictionary *d, NSMutableDictionary *bu, NSMutableDictionary *bt, NSArray *tu, NSArray *tt, uint64_t sig, RBKSpan sp, BOOL user) {
    // the tables being filled are copies nobody else touches until the read ends
    RBKCtl *C = calloc(2, sizeof(RBKCtl)); NSMutableDictionary *B[2] = { [bu mutableCopy], [bt mutableCopy] }; long total = 0;
    for (int i = 0; i < 2; i++) { for (NSString *k in @[@"e", @"k", @"v", @"s", @"have"]) if (B[i][k]) B[i][k] = [B[i][k] mutableCopy]; [B[i] removeObjectForKey:@"seg"]; C[i].n = sp.n; C[i].k = [B[i][@"k"] mutableBytes]; C[i].have = [B[i][@"have"] mutableBytes]; BOOL v = [B[i][@"voice"] boolValue]; C[i].e = v ? [B[i][@"e"] mutableBytes] : NULL; C[i].v = v ? [B[i][@"v"] mutableBytes] : NULL; C[i].s = v ? [B[i][@"s"] mutableBytes] : NULL; }
    int par = (int)MAX(2, MIN(8, (long)[NSProcessInfo processInfo].activeProcessorCount - 2)); NSMutableData *pd = [NSMutableData data]; NSArray *td[2] = { tu, tt };
    for (int i = 0; i < 2; i++) for (NSArray *r in td[i]) total += [r[1] longValue] - [r[0] longValue];
    long len = MAX(2000, (total / par + 99) / 100 * 100); for (int i = 0; i < 2; i++) for (NSArray *r in td[i]) for (long f = [r[0] longValue], z = [r[1] longValue]; f < z; f += len) { long e = MIN(z, f + len); if (z - e < 1000) e = z; RBKPiece p = { f, e, C[i].e ? 0 : 1 }; int x = i; [pd appendBytes:&p length:sizeof p]; [pd appendBytes:&x length:sizeof x]; if (e == z) break; }
    size_t rec = sizeof(RBKPiece) + sizeof(int); long np = pd.length / rec; C[0].total = total; NSString *und = d[@"under"]; NSSet *rs[2]; NSString *ids[2] = { und, uid };
    for (int i = 0; i < 2; i++) { NSMutableSet *s = [NSMutableSet set]; BOOL sub = rbm_parentOf(root, ids[i]) != nil; for (id r in [msg0(root, "roles") copy]) if (!rbIsMixSubrole(r) && rbRoleInBus(r, ids[i], sub)) [s addObject:r]; rs[i] = s; }
    NSData *g[2] = { rbk_gain(root, und, sp.start, sp.n, YES), rbk_gain(root, uid, sp.start, sp.n, YES) }; NSString *gk = [rbk_gainKey(root, und) stringByAppendingString:rbk_gainKey(root, uid)];
    NSArray *R = @[rs[0], rs[1]], *G = @[g[0] ?: [NSNull null], g[1] ?: [NSNull null]]; NSMutableDictionary *b0 = B[0], *b1 = B[1]; double t0 = CACurrentMediaTime(); BOOL empty0 = !rs[0].count, empty1 = !rs[1].count;
    gDKJob = [@{ @"key": key, @"uid": uid, @"sig": @(sig), @"ctl": [NSValue valueWithPointer:C], @"gen": @(gRBGen) } mutableCopy]; rbk_say(uid, @"Analyzing"); rb_log(@"duck: reading %.0f s in %ld piece(s) for %@ under %@", total / 100.0, np, rbm_nameOf(root, uid), rbm_nameOf(root, und));
    id act = [[NSProcessInfo processInfo] beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical reason:@"Reading the mix for ducking"];      // without it macOS throttles a background Final Cut to a crawl
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __block volatile long next = 0; __block volatile int bad = 0;
        dispatch_apply(MIN((long)par, np), dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^(size_t w) { for (;;) { long i = __sync_fetch_and_add(&next, 1); if (i >= np || C[0].cancel) break; RBKPiece p; int x; memcpy(&p, (char *)pd.bytes + i * rec, sizeof p); memcpy(&x, (char *)pd.bytes + i * rec + sizeof p, sizeof x);
            if (x ? empty1 : empty0) { memset(C[x].have + p.f0, 1, p.f1 - p.f0); continue; } C[x].cancel = C[0].cancel; @try { if (!rbk_readPiece(p, root, R[x], G[x] == [NSNull null] ? nil : G[x], &C[x], sp.total)) bad = 1; } @catch (id e) { bad = 1; rb_log(@"duck: read exception %@", e); } } });
        BOOL full = !rbk_todo(b0).count && !rbk_todo(b1).count; if (full && !C[0].cancel) (void)rbk_speechOf(b0);
        dispatch_async(dispatch_get_main_queue(), ^{ @try {
            if (act) [[NSProcessInfo processInfo] endActivity:act]; gDKJob = nil; gDKLast[2] = CACurrentMediaTime() - t0; id r2 = rbm_root(); BOOL here = r2 && [rbk_key() isEqual:key]; BOOL same = here && [[rbk_gainKey(r2, und) stringByAppendingString:rbk_gainKey(r2, uid)] isEqual:gk];
            rb_log(@"duck: read ended after %.1f s: cancel=%d failed=%d complete=%d faders as before=%d", gDKLast[2], C[0].cancel, bad, full, same);
            { if (same) { rbk_keep(rbk_ck(key, und), b0); rbk_keep(rbk_ck(key, uid), b1); } }      // also a broken-off read: what it finished stays valid for clips that did not change
            if (here) { if (bad && !C[0].cancel) { rbk_say(uid, @"Could Not Read"); gDKSeen[[key stringByAppendingString:uid]] = [@{ @"gen": @(gRBGen), @"sig": @(sig), @"due": @YES, @"since": @(CACurrentMediaTime() + 60) } mutableCopy]; } else if (C[0].cancel != 1) rbk_update(uid, user || C[0].cancel == 2); }      // broken off by an edit: the poll starts again once the editor pauses
            free(C); } @catch (id e) { gDKJob = nil; rb_log(@"duck: finish exception %@", e); } }); }); }
static void rbk_poll(void) {      // once a second from the plugin's poll: progress, and dips that no longer match the edit
    id root = rbm_root(); NSString *key = rbk_key(); if (!root || !key) return; NSDictionary *all = rbk_all(key);
    static NSString *lastKey; if (![key isEqual:lastKey]) { lastKey = key; [gDKState removeAllObjects]; }      // built-in roles have the same id in every project
    if (gDKJob) { RBKCtl *C = [gDKJob[@"ctl"] pointerValue]; NSString *u = gDKJob[@"uid"]; long t = MAX(1, C->total), dn = C[0].done + C[1].done;
        if (![gDKJob[@"key"] isEqual:key]) { C->cancel = 1; C[1].cancel = 1; } else { if (!C->cancel) rbk_say(u, [NSString stringWithFormat:@"Analyzing %ld%%", MIN(99, dn * 100 / t)]);
            if ([gDKJob[@"gen"] longValue] != gRBGen) { gDKJob[@"gen"] = @(gRBGen); NSDictionary *d = rbk_get(root, u); if (![d[@"on"] boolValue] || rbk_sigNow(root, u, d, NULL, NULL, NULL, NULL, NULL) != [gDKJob[@"sig"] unsignedLongLongValue]) { rb_log(@"duck: the edit changed, read broken off"); C->cancel = 1; C[1].cancel = 1; } } } }
    if (!all.count) return; if (!gDKSeen) gDKSeen = [NSMutableDictionary dictionary]; double now = CACurrentMediaTime();
    for (NSString *uid in all) { if (![all[uid][@"on"] boolValue] || !rbm_nameOf(root, uid)) continue; if (gDKJob && [gDKJob[@"uid"] isEqual:uid]) continue;
        NSString *sk = [key stringByAppendingString:uid]; NSMutableDictionary *s = gDKSeen[sk]; if (s && [s[@"gen"] longValue] == gRBGen && ![s[@"due"] boolValue]) continue;
        if (!s || [s[@"gen"] longValue] != gRBGen) { NSDictionary *d = rbk_get(root, uid); uint64_t sig = rbk_sigNow(root, uid, d, NULL, NULL, NULL, NULL, NULL); BOOL ok = [d[@"stamp"] isEqual:rbk_stamp(sig, d, rbk_curveHash(rbm_stack(root, uid, NO, NULL)))];
            if (!s || [s[@"sig"] unsignedLongLongValue] != sig || ok) { double since = now; if (!s) since = now - 1; s = [@{ @"sig": @(sig), @"since": @(since) } mutableCopy]; gDKSeen[sk] = s; } s[@"gen"] = @(gRBGen); s[@"due"] = @(!ok); if (ok) { rbk_say(uid, rbk_resText(d[@"res"])); continue; } }
        if (now - [s[@"since"] doubleValue] < 2 || NSEvent.pressedMouseButtons) { if (now - [s[@"since"] doubleValue] >= 0) rbk_say(uid, @"Updating"); continue; }      // wait until the editor pauses
        if (rbm_isPlayingNow()) { rbk_say(uid, @"Updates When Stopped"); continue; }
        NSString *r = rbk_update(uid, NO); if ([r isEqual:@"up to date"] || [r isEqual:@"applied"]) s[@"due"] = @NO; }
}
static void rbk_forget(NSString *uid) { NSString *k = rbk_key(); if (rbk_all(k)[uid]) rbk_put(k, uid, nil); }
// ---------- what the inspector does ----------
static NSDictionary *rbk_capture(id root, NSString *uid, BOOL level) { id st = rbm_stack(root, uid, NO, NULL); NSMutableDictionary *d = [@{ @"set": rbk_all(seqKeyOf(root))[uid] ?: [NSNull null], @"duck": [rbk_keyList(msg0(st, "audioDuckingChannel")) copy] } mutableCopy]; id cs = level ? msg0(rbm_levelCh(st), "channelState") : nil; if (cs) d[@"level"] = [cs copy]; return d; }
// Final Cut keeps ONE undo history for all projects and libraries, and Dialogue / Music have the same role id everywhere: a step belongs to the project
// it was made in. Undone while another project is open it changes nothing there (skip = the way back, redo, must do nothing either).
static void rbk_undo(NSUndoManager *um, NSString *uid, NSDictionary *was, NSString *name, NSString *home, BOOL skip) {
    [um registerUndoWithTarget:[NSBlockOperation class] handler:^(id t) { id root = rbm_root(); NSString *key = rbk_key();
        if (skip || !root || ![key isEqual:home]) { rbk_undo(um, uid, was, name, home, !skip); if (!skip) { rb_log(@"duck: undo step '%@' belongs to another project, nothing changed", name); NSBeep(); } return; }
        NSDictionary *cur = rbk_capture(root, uid, was[@"level"] != nil); id st = rbm_stack(root, uid, NO, NULL);
        rbk_writeCurve(st, was[@"duck"]); if (was[@"level"]) { rbm_clearKeys(st); ((void(*)(id,SEL,id))objc_msgSend)(rbm_levelCh(st), SEL_("configureWithChannelState:"), was[@"level"]); }
        rbk_put(key, uid, was[@"set"] == [NSNull null] ? nil : was[@"set"]); [gDKState removeObjectForKey:uid]; [gDKSeen removeObjectForKey:[key stringByAppendingString:uid]]; rbk_undo(um, uid, cur, name, home, NO); rbm_afterChange(@[uid], @"ducking undo"); rbf_rebaseline(uid); rbku_refresh(uid); }];
    [um setActionName:name]; }
static void rbk_step(NSString *uid, NSDictionary *was, NSString *name) { NSUndoManager *um = seqUndoManager(); if (!um) return; [um beginUndoGrouping]; rbk_undo(um, uid, was, name, rbk_key(), NO); [um endUndoGrouping]; }
static NSString *rbk_set(NSString *uid, NSDictionary *ch, NSString *name) {
    id root = rbm_root(); NSString *key = rbk_key(); if (!root || !key || !rbk_canDuck(root, uid)) return @"this mix cannot be ducked"; NSDictionary *was = rbk_capture(root, uid, NO), *old = rbk_get(root, uid); NSMutableDictionary *d = [old mutableCopy]; [d addEntriesFromDictionary:ch]; if ([d isEqual:old] && !ch[@"again"]) return @"no change";
    [d removeObjectForKey:@"again"]; BOOL on = [d[@"on"] boolValue]; double st = rbk_start(root); long n = (long)(rbk_total(root) * 100);
    if (on && (![old[@"on"] boolValue] || ch[@"again"])) { d[@"refT"] = @(rbk_ref(root, uid, st, n)); d[@"refU"] = @(rbk_ref(root, d[@"under"], st, n)); } else if (on && ch[@"under"]) d[@"refU"] = @(rbk_ref(root, d[@"under"], st, n));
    if (ch[@"again"]) for (NSString *u in @[uid, d[@"under"]]) { NSString *ck = rbk_ck(key, u); if (!gDKBus) gDKBus = [NSMutableDictionary dictionary]; gDKBus[ck] = [NSNull null]; [d removeObjectForKey:@"stamp"]; }
    rbk_put(key, uid, d); [gDKSeen removeObjectForKey:[key stringByAppendingString:uid]]; rbk_step(uid, was, name); rb_log(@"duck: %@ %@ %@", name, rbm_nameOf(root, uid), ch);
    if (!on) { if (gDKJob && [gDKJob[@"uid"] isEqual:uid]) { RBKCtl *C = [gDKJob[@"ctl"] pointerValue]; C[0].cancel = C[1].cancel = 1; } id s = rbm_stack(root, uid, NO, NULL); [gDKState removeObjectForKey:uid]; if (msg0(s, "audioDuckingChannel")) { rbk_writeCurve(s, nil); rbm_afterChange(@[uid], @"ducking"); rbf_rebaseline(uid); } rbku_refresh(uid); return @"off"; }
    return rbk_update(uid, YES); }
// dips -> ordinary Volume keyframes (four per dip: down from / to, up from / to), Ducking off; one undo step
static NSArray *rbk_thin(NSArray *k) {      // drops the in-between keys of the soft fades
    if (k.count < 3) return k; NSMutableArray *o = [NSMutableArray arrayWithObject:k[0]]; double (^db)(NSArray *) = ^(NSArray *x) { return 20 * log10(fmax(1e-4, [x[1] doubleValue])); }; NSUInteger i = 0;
    while (i + 1 < k.count) { NSUInteger best = i + 1; for (NSUInteger j = i + 2; j < k.count; j++) { double ta = [k[i][0] doubleValue], tb = [k[j][0] doubleValue], a = db(k[i]), b = db(k[j]), tol = fmax(.3, .14 * fabs(a - b)); BOOL ok = YES; for (NSUInteger q = i + 1; ok && q < j; q++) { double u = ([k[q][0] doubleValue] - ta) / (tb - ta); ok = fabs(db(k[q]) - (a + (b - a) * u)) <= tol; } if (ok) best = j; else if (j - i > 8) break; } [o addObject:k[best]]; i = best; }
    return o; }
static NSString *rbk_convert(NSString *uid) {
    id root = rbm_root(); NSString *key = rbk_key(); id st = root ? rbm_stack(root, uid, NO, NULL) : nil; NSArray *dk = rbk_keyList(msg0(st, "audioDuckingChannel")); if (!dk.count) { NSBeep(); return @"no dips to convert"; }
    NSDictionary *was = rbk_capture(root, uid, YES); NSArray *th = rbk_thin(dk); NSMutableArray *ts = [NSMutableArray array]; for (NSArray *k in th) [ts addObject:k[0]];
    for (NSDictionary *k in rbm_keys(st)) { double t = [k[@"seconds"] doubleValue]; BOOL near = NO; for (NSNumber *x in ts) if (fabs(x.doubleValue - t) < .02) near = YES; if (!near) [ts addObject:@(t)]; } [ts sortUsingSelector:@selector(compare:)];
    NSMutableArray *v = [NSMutableArray array]; NSUInteger i = 0; for (NSNumber *t in ts) { while (i < th.count && [th[i][0] doubleValue] <= t.doubleValue + 1e-6) i++; double g; if (!i) g = [th[0][1] doubleValue]; else if (i == th.count) g = [th[i-1][1] doubleValue]; else { double a = [th[i-1][0] doubleValue], b = [th[i][0] doubleValue], x = 20 * log10(fmax(1e-4, [th[i-1][1] doubleValue])), y = 20 * log10(fmax(1e-4, [th[i][1] doubleValue])); g = pow(10, (x + (y - x) * (t.doubleValue - a) / (b - a)) / 20); } [v addObject:@(rbm_dB(rbm_levelAt(st, t.doubleValue) * g))]; }
    rbm_clearKeys(st); for (NSUInteger j = 0; j < ts.count; j++) rbm_setKey(st, [ts[j] doubleValue], [v[j] doubleValue]); rbk_writeCurve(st, nil);
    NSMutableDictionary *d = [rbk_get(root, uid) mutableCopy]; d[@"on"] = @NO; [d removeObjectForKey:@"stamp"]; rbk_put(key, uid, d); [gDKState removeObjectForKey:uid]; rbk_step(uid, was, @"Convert Ducking to Keyframes"); rbm_afterChange(@[uid], @"ducking"); rbf_rebaseline(uid); rbku_refresh(uid);
    return [NSString stringWithFormat:@"%lu ducking keys -> %lu volume keyframes", (unsigned long)dk.count, (unsigned long)ts.count]; }
#ifdef ROLEBUS_TEST_ACCESSORS
static NSString *rbk_pInfo(id s, SEL c, NSString *role) { return RBM_ON_MAIN(({ id root = rbm_root(); NSString *u = rbm_resolve(root, role), *k = rbk_key(); NSDictionary *d = rbk_get(root, u); NSArray *q = rbk_keyList(msg0(rbm_stack(root, u, NO, NULL), "audioDuckingChannel")); double lo = 1; for (NSArray *x in q) lo = fmin(lo, [x[1] doubleValue]);
    [NSString stringWithFormat:@"%@ can=%d status='%@' keys=%lu lowest=%.2f dB set=%@ choices=%@ job=%@ ms(sig,table,readS,apply)=%.1f,%.1f,%.1f,%.1f note=%@ saved=%d", rbm_nameOf(root, u), rbk_canDuck(root, u), rbk_status(root, u), (unsigned long)q.count, 20 * log10(lo), d, [[rbk_choices(root, u) valueForKey:@"name"] componentsJoinedByString:@","], gDKJob[@"uid"] ? @"running" : @"-", gDKLast[0], gDKLast[1], gDKLast[2], gDKLast[3], gDKNote, rbk_all(k)[u] != nil]; })); }
static NSString *rbk_pSet(id s, SEL c, NSString *role, NSString *js) { return RBM_ON_MAIN(({ id root = rbm_root(); NSMutableDictionary *d = [[NSJSONSerialization JSONObjectWithData:[js dataUsingEncoding:4] options:0 error:nil] mutableCopy]; if (d[@"under"]) d[@"under"] = rbm_resolve(root, d[@"under"]) ?: d[@"under"]; rbk_set(rbm_resolve(root, role), d, @"Change Ducking"); })); }
static NSString *rbk_pConvert(id s, SEL c, NSString *role) { return RBM_ON_MAIN(rbk_convert(rbm_resolve(rbm_root(), role))); }
static NSString *rbk_pDump(id s, SEL c, NSString *role, NSString *path) { return RBM_ON_MAIN(({ id root = rbm_root(); NSString *u = rbm_resolve(root, role), *k = rbk_key(); NSDictionary *d = rbk_get(root, u); id st = rbm_stack(root, u, NO, NULL); NSMutableDictionary *o = [@{ @"keys": rbk_keyList(msg0(st, "audioDuckingChannel")), @"level": [rbm_keys(st) valueForKey:@"dB"], @"levelT": [rbm_keys(st) valueForKey:@"seconds"], @"songs": rbk_songs(root, u, rbk_start(root)), @"start": @(rbk_start(root)), @"total": @(rbk_total(root)) } mutableCopy];
    NSMutableDictionary *b = rbk_cached(rbk_ck(k, d[@"under"])); if (b) { NSData *g = rbk_speechOf(b); const DKSeg *q = g.bytes; NSMutableArray *l = [NSMutableArray array]; for (NSUInteger i = 0; i < g.length / sizeof *q; i++) [l addObject:@[@(q[i].a), @(q[i].b), @(q[i].lev)]]; o[@"seg"] = l; o[@"items"] = b[@"items"]; }
    [[NSJSONSerialization dataWithJSONObject:o options:0 error:nil] writeToFile:path atomically:YES]; @"ok"; })); }
#endif
static void rbk_register(Class meta) {
#ifdef ROLEBUS_TEST_ACCESSORS
    class_replaceMethod(meta, SEL_("rb_k_info:"), (IMP)rbk_pInfo, "@@:@"); class_replaceMethod(meta, SEL_("rb_k_set:json:"), (IMP)rbk_pSet, "@@:@@"); class_replaceMethod(meta, SEL_("rb_k_convert:"), (IMP)rbk_pConvert, "@@:@"); class_replaceMethod(meta, SEL_("rb_k_dump:path:"), (IMP)rbk_pDump, "@@:@@");
#else
    (void)meta;
#endif
}
