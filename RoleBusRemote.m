// RoleBusRemote.m -- commands for hardware control surfaces (CommandPost, or anything that talks to SpliceKit's local JSON-RPC port).
// Included from RoleBus.m. RoleBusMackie.m calls rr_handle directly; the bridge commands below exist in test builds only.
//
// Commands (all under kRRPrefix; a good reply has ok = true; a refused one reaches the client as a JSON-RPC error with a message):
//   connect    {client}                       keep meters + change events running for this client; reply = same as "state"
//   disconnect {}
//   state      {}                             every strip, left to right as in the mixer (Master first, a role before its subroles)
//   level      {strip, phase, dB | position | deltaDB}
//   pan        {strip, phase, pan | delta}    -100 ... 100
//   mute / solo / arm  {strip, on}            without "on" = toggle
// strip = uid or name from "state" (use the uid). position = 0 (bottom, -inf) ... 1 (top, +6 dB) on the mixer's own fader scale, 0 dB = "unity" in the state reply.
// phase = "begin" (fader touched), "move", "end" (let go); without a phase the move ends by itself after kRRIdle seconds.
// One gesture = one undo step, and the level is heard while it moves (same path as dragging the fader on screen).
// Overlapping gestures on several strips are one undo step.
//
// Events (subscribe with events.subscribe {patterns:["rolesMixer"]}; type "rolesMixer"):
//   kind "layout"  strips, their order or the project changed: call "state" again
//   kind "values"  strips: only those whose level / pan / mute / solo / arm changed; moving = a surface is holding it (do not drive its motor)
// Commands also keep the client alive; after kRRClientTimeout seconds without one the meters and events stop.

#define kRRPrefix @"com.innerparakeet.rolebus.remote."
#define kRRIdle 0.4
#define kRRTouchTimeout 30.0
#define kRRClientTimeout 300.0

// first part of SpliceKitPluginAPI (apiVersion 1), same layout as SpliceKit's Sources/SpliceKitPluginAPI.h
typedef struct {
    int apiVersion;
    const char *pluginId, *dataPath;
    void (*registerMethod)(NSString *, NSDictionary *(^)(NSDictionary *), NSDictionary *);
    void (*unregisterMethod)(NSString *);
    void (*log)(NSString *, ...);
    void (*executeOnMainThread)(dispatch_block_t);
    void (*executeOnMainThreadAsync)(dispatch_block_t);
    void (*broadcastEvent)(NSDictionary *);
    void *storeHandle, *resolveHandle, *releaseHandle, *swizzleMethod, *unswizzleMethod;
    NSDictionary *(*callMethod)(NSDictionary *);
} RRApi;
static RRApi gRR; static BOOL gRRHave;

// All state below is main-thread only.
static CFAbsoluteTime gRRAlive; static BOOL gRRActive; static dispatch_source_t gRRTimer;
static NSMutableDictionary *gRRMoves;       // uid -> gesture {kind, dB0, dB, pan, trim, touch, t, held}; non-nil while a group is open
static NSString *gRRKey, *gRRLayout; static NSDictionary *gRRSent;

static double rr_dbToPos(double dB) { return dB <= -99 ? 0 : 1 - rbx_afrac(dB); }
static double rr_posToDB(double p) { p = MAX(0, MIN(1, p)); double d = rbx_adb(1 - p); return d < -59.95 ? -100 : d; }
static NSNumber *rr_num(NSDictionary *p, NSString *k) { id v = p[k]; return [v isKindOfClass:[NSNumber class]] && isfinite([v doubleValue]) ? v : nil; }
static NSDictionary *rr_err(NSString *m) { return @{ @"ok": @NO, @"error": m }; }
static BOOL rr_playing(void) { @try { return bool0(activeTimeline(), "isPlaying"); } @catch (id e) { return NO; } }
static NSString *rr_blocked(void) {
    if (!gEnabled) return @"Roles Based Mixer is switched off";
    if (gRBNBusy) return @"Convert to Native Mix is running";
    if (!rbm_root()) return @"no open project";
    if (rb_idleHere()) return @"not available here (inside a compound clip, or a Native Mix project)";
    return nil;
}
static NSArray *rr_order(void) {      // @[ @{uid, name, kind, parent} ], the mixer's own order
    NSMutableArray *a = [NSMutableArray arrayWithObject:@{ @"uid": kMasterUID, @"name": @"Master", @"kind": @"master" }];
    NSDictionary *g = rbx_subGroups(NO);
    for (NSDictionary *r in rbx_roles()) {
        [a addObject:@{ @"uid": r[@"uid"], @"name": r[@"name"], @"kind": @"role" }];
        for (NSDictionary *s in g[r[@"uid"]]) [a addObject:@{ @"uid": s[@"uuid"], @"name": s[@"name"], @"kind": @"subrole", @"parent": r[@"uid"] }];
    }
    return a;
}
static NSDictionary *rr_values(id root, NSString *u, double t, NSSet *solo) {
    NSDictionary *mv = gRRMoves[u]; double dB = [mv[@"kind"] isEqual:@"level"] ? [mv[@"dB"] doubleValue] : [[RBBus busForUID:u] levelDBAtSeconds:t];
    if (!isfinite(dB)) dB = 0; if (dB < -99) dB = -100;
    double pan = [RBBusModel panAtSeconds:t forRole:u]; if (!isfinite(pan)) pan = 0;
    NSInteger m = rbx_muteState(root, u), s = [u isEqual:kMasterUID] ? 0 : rbx_soloState(root, u, solo);
    return @{ @"uid": u, @"levelDB": @(round(dB * 100) / 100), @"position": @(round(rr_dbToPos(dB) * 10000) / 10000), @"pan": @(round(pan * 10) / 10),
              @"mute": @((BOOL)(m == 1)), @"muteImplied": @((BOOL)(m == 2)), @"solo": @((BOOL)(s == 1)), @"soloImplied": @((BOOL)(s == 2)), @"arm": @([RBBusModel isArmedForRole:u]), @"moving": @([mv[@"held"] boolValue]) };
}
static NSDictionary *rr_state(void) {
    NSString *b = rr_blocked(); if (b) return rr_err(b);
    id root = rbm_root(); double t = rbx_now(); NSSet *solo = rbx_soloed(); NSMutableArray *a = [NSMutableArray array]; NSUInteger i = 0;
    for (NSDictionary *s in rr_order()) { NSMutableDictionary *d = [rr_values(root, s[@"uid"], t, solo) mutableCopy]; [d addEntriesFromDictionary:s]; d[@"index"] = @(i++); [a addObject:d]; }
    return @{ @"ok": @YES, @"api": @1, @"project": seqNameOf(root) ?: @"", @"projectID": seqKeyOf(root).lastPathComponent.stringByDeletingPathExtension ?: @"", @"mixesShown": @(!rbx_hiddenNow()), @"playing": @(rr_playing()), @"unity": @(rr_dbToPos(0)), @"strips": a };
}

// ---------- gestures ----------
// One group for all strips: a strip that was let go stays in the group (with its starting level) until every strip is let go. The live
// trim is relative to the level in the playing stream, and that stream is only rebuilt when the group is committed.
static void rr_closeGroup(BOOL commit) {
    if (!gRRMoves) return;
    NSDictionary *mv = gRRMoves; gRRMoves = nil; gRRKey = nil;
    if (commit) { NSString *r = rbm_end(); rb_log(@"remote: gesture on %lu strip(s) -> %@", (unsigned long)mv.count, r); }
    else {        // another project came to the front in the middle of a move: its undo stack and store must not get this edit
        if (gEditDepth > 0 && --gEditDepth == 0) gEditBefore = nil;
        rb_log(@"remote: project changed during a move, edit left without an undo step"); }
    if (!rr_playing()) for (NSString *u in mv) if ([mv[u][@"trim"] boolValue]) rbm_trimClear(u);
}
static void rr_checkMoves(void) {
    if (!gRRMoves) return;
    if (![seqKeyOf(rbm_root()) isEqual:gRRKey]) { rr_closeGroup(NO); return; }
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent(); BOOL any = NO;
    for (NSMutableDictionary *m in gRRMoves.allValues) {
        if (![m[@"held"] boolValue]) continue;
        if (now - [m[@"t"] doubleValue] > ([m[@"touch"] boolValue] ? kRRTouchTimeout : kRRIdle)) m[@"held"] = @NO; else any = YES;
    }
    if (!any) rr_closeGroup(YES);
}
static NSMutableDictionary *rr_gesture(NSString *u, NSString *kind) {
    id root = rbm_root();
    if (gRRMoves && ![seqKeyOf(root) isEqual:gRRKey]) rr_closeGroup(NO);
    if (gRRMoves[u] && ![gRRMoves[u][@"kind"] isEqual:kind]) rr_closeGroup(YES);      // level and pan of the same strip: two undo steps
    if (!gRRMoves) { rbm_begin([kind isEqual:@"pan"] ? @"Set Bus Pan" : @"Set Bus Level"); gRRMoves = [NSMutableDictionary dictionary]; gRRKey = seqKeyOf(root); }
    NSMutableDictionary *m = gRRMoves[u];
    if (!m) {
        double t = rbx_now(); m = gRRMoves[u] = [NSMutableDictionary dictionaryWithDictionary:@{ @"kind": kind, @"touch": @NO }];
        if ([kind isEqual:@"level"]) { double d = [[RBBus busForUID:u] levelDBAtSeconds:t]; if (!isfinite(d)) d = 0; m[@"dB0"] = m[@"dB"] = @(d); m[@"trim"] = @(rr_playing() && d > -95 && rbm_trimBegin(u)); }
        else m[@"pan"] = @([RBBusModel panAtSeconds:t forRole:u]);
    }
    m[@"held"] = @YES; m[@"t"] = @(CFAbsoluteTimeGetCurrent()); return m;
}
static NSDictionary *rr_continuous(NSDictionary *p, NSString *u, NSString *kind) {
    BOOL level = [kind isEqual:@"level"]; NSString *ph = [p[@"phase"] isKindOfClass:[NSString class]] ? p[@"phase"] : nil;
    if (ph && ![@[@"begin", @"move", @"end"] containsObject:ph]) return rr_err(@"phase must be begin, move or end");
    NSNumber *abs = level ? rr_num(p, @"dB") : rr_num(p, @"pan"), *rel = level ? rr_num(p, @"deltaDB") : rr_num(p, @"delta"), *pos = level ? rr_num(p, @"position") : nil;
    BOOL has = abs || rel || pos;
    if (!has && !ph) return rr_err(level ? @"give dB, position or deltaDB" : @"give pan or delta");
    if (!has && [ph isEqual:@"end"] && !gRRMoves[u]) return @{ @"ok": @YES };      // let go of a fader that never moved
    if (!has && [ph isEqual:@"move"]) return rr_err(@"a move needs a value");
    if (has && !rbx_ensureShown(@"control surface")) return rr_err(@"could not show the role mixes");
    if (!has && [ph isEqual:@"begin"] && rbx_hiddenNow()) return @{ @"ok": @YES };      // a touch alone never shows the mixes
    NSMutableDictionary *m = rr_gesture(u, kind);
    if (ph) m[@"touch"] = @YES;      // a client that sends phases will also send "end" (also when "begin" came while the mixes were hidden and opened nothing)
    NSString *r = nil;
    if (has && level) {
        double cur = [m[@"dB"] doubleValue], dB = abs ? abs.doubleValue : pos ? rr_posToDB(pos.doubleValue) : MAX(cur, -60) + rel.doubleValue;
        dB = MIN(6, dB); if (dB < -59.95) dB = -100;      // same range as the fader on screen
        r = [RBBusModel faderSetDB:dB currentDB:cur forRole:u];
        if (![r hasPrefix:@"ERR"] && ![r hasPrefix:@"NaN"]) { m[@"dB"] = @(dB); if ([m[@"trim"] boolValue]) rbm_trimSet(u, pow(10, (dB - [m[@"dB0"] doubleValue]) / 20.0)); r = nil; }
    } else if (has) {
        double cur = [m[@"pan"] doubleValue], v = MAX(-100, MIN(100, abs ? abs.doubleValue : cur + rel.doubleValue));
        r = [RBBusModel panDragTo:v currentPan:cur forRole:u]; if (![r hasPrefix:@"ERR"] && ![r hasPrefix:@"NaN"]) { m[@"pan"] = @(v); r = nil; }
    }
    if ([ph isEqual:@"end"]) { m[@"held"] = @NO; rr_checkMoves(); }
    if (r) return rr_err(r);
    return level ? @{ @"ok": @YES, @"levelDB": m[@"dB"], @"position": @(rr_dbToPos([m[@"dB"] doubleValue])) } : @{ @"ok": @YES, @"pan": m[@"pan"] };
}
static NSDictionary *rr_switch(NSDictionary *p, NSString *u, NSString *what) {
    BOOL solo = [what isEqual:@"solo"], mute = [what isEqual:@"mute"];
    if (solo && [u isEqual:kMasterUID]) return rr_err(@"Master has no solo");
    if (!rbx_ensureShown(@"control surface")) return rr_err(@"could not show the role mixes");
    BOOL (^now)(void) = ^BOOL { return mute ? rbx_muteState(rbm_root(), u) == 1 : solo ? rbx_soloState(rbm_root(), u, rbx_soloed()) == 1 : [RBBusModel isArmedForRole:u]; };
    BOOL was = now(), on = rr_num(p, @"on") ? [p[@"on"] boolValue] : !was;
    if (on != was) { if (mute) rbx_setMuted(u, on); else if (solo) rbx_setSolo(u, on); else [RBBusModel setArmed:on forRole:u]; gRBGen++; }
    if (gRBXMixView) ((void(*)(id,SEL))objc_msgSend)(gRBXMixView, @selector(noteChanged));
    BOOL is = now(); if (is != on) return rr_err([NSString stringWithFormat:@"%@ did not change", what]);
    return @{ @"ok": @YES, @"on": @(is) };
}

// ---------- change events ----------
static void rr_send(NSDictionary *d) { if (gRRHave && gRR.broadcastEvent) { NSMutableDictionary *e = [d mutableCopy]; e[@"type"] = @"rolesMixer"; gRR.broadcastEvent(e); } }
static BOOL gMCOn; static void mc_refresh(NSArray *order, NSDictionary *cur);      // RoleBusMackie.m
static void rr_poll(void) {
    @try {
        rr_checkMoves();
        if (!gRRActive && !gMCOn) { if (!gRRMoves) { dispatch_source_cancel(gRRTimer); gRRTimer = nil; } return; }
        if (gRRActive && CFAbsoluteTimeGetCurrent() - gRRAlive > kRRClientTimeout && !gRRMoves) { gRRActive = NO; gRRLayout = nil; gRRSent = nil; rb_log(@"remote: client silent for %.0f s, events off", kRRClientTimeout); }
        if (gOwnEdit || gEnforcing) return;
        static int n; n++;
        static NSArray *order; BOOL off = rr_blocked() != nil; id root = off ? nil : rbm_root();
        if (n % 10 == 0 || !gRRLayout) {      // twice a second
            NSMutableString *sg = [NSMutableString stringWithString:off ? @"off" : (seqKeyOf(root) ?: @"?")]; order = off ? @[] : rr_order();
            for (NSDictionary *s in order) [sg appendFormat:@"|%@:%@", s[@"uid"], s[@"name"]];
            if (![sg isEqual:gRRLayout]) { gRRLayout = sg; gRRSent = nil; rr_send(@{ @"kind": @"layout" }); }
        }
        if (off) { mc_refresh(nil, nil); return; }
        if (n % 2 && !gMCOn) return;          // events ten times a second, a surface twenty
        double t = rbx_now(); NSSet *solo = rbx_soloed(); NSMutableDictionary *cur = [NSMutableDictionary dictionary]; NSMutableArray *ch = [NSMutableArray array];
        for (NSDictionary *s in order) { NSString *u = s[@"uid"]; NSDictionary *v = rr_values(root, u, t, solo); cur[u] = v; if (gRRSent && ![gRRSent[u] isEqual:v]) [ch addObject:v]; }
        mc_refresh(order, cur); if (!gRRActive || n % 2) return;
        gRRSent = cur; if (ch.count) rr_send(@{ @"kind": @"values", @"strips": ch });
    } @catch (id e) { rb_log(@"remote: poll exception %@", e); }
}
static void rr_startTimer(void) {
    if (gRRTimer) return;
    gRRTimer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(gRRTimer, dispatch_time(DISPATCH_TIME_NOW, 0), NSEC_PER_SEC / 20, NSEC_PER_SEC / 100);
    dispatch_source_set_event_handler(gRRTimer, ^{ rr_poll(); }); dispatch_resume(gRRTimer);
}
static BOOL rr_wantsMeters(void) { return gRRActive || gMCOn; }      // rb_startWantPoll: every strip needs its meter tap, which also carries the live level

static NSDictionary *rr_handle(NSString *cmd, NSDictionary *p) {
    if ([cmd isEqual:@"disconnect"]) { rr_closeGroup(YES); gRRActive = NO; gRRLayout = nil; gRRSent = nil; rb_log(@"remote: disconnected"); return @{ @"ok": @YES }; }
    gRRAlive = CFAbsoluteTimeGetCurrent();
    if ([cmd isEqual:@"connect"]) { if (!gRRActive) rb_log(@"remote: connected (%@)", [p[@"client"] isKindOfClass:[NSString class]] ? p[@"client"] : @"unnamed"); gRRActive = YES; rr_startTimer(); return rr_state(); }
    if ([cmd isEqual:@"state"]) return rr_state();
    NSString *b = rr_blocked(); if (b) return rr_err(b);
    id sp = p[@"strip"]; NSString *u = [sp isKindOfClass:[NSString class]] ? rbm_resolve(rbm_root(), sp) : nil;
    if (!u) return rr_err(@"no such strip in this project");
    rr_startTimer();
    return [cmd isEqual:@"level"] || [cmd isEqual:@"pan"] ? rr_continuous(p, u, cmd) : rr_switch(p, u, cmd);
}
#ifdef ROLEBUS_TEST_ACCESSORS      // only the test scripts use these over the bridge; release builds take hardware through CommandPost (RoleBusMackie.m) alone
static void rr_register(void *api) {
    const RRApi *a = api; if (gRRHave || !a || a->apiVersion < 1 || !a->registerMethod) return;
    gRR = *a; gRRHave = YES;
    NSDictionary *about = @{ @"connect": @"Start change events for a control surface; returns all strips", @"disconnect": @"Stop change events", @"state": @"All mixer strips in screen order",
        @"level": @"Move a fader {strip, phase, dB|position|deltaDB}", @"pan": @"Turn a pan knob {strip, phase, pan|delta}", @"mute": @"Mute {strip, on}", @"solo": @"Solo {strip, on}", @"arm": @"Record keyframes while playing {strip, on}" };
    for (NSString *cmd in about)
        gRR.registerMethod([kRRPrefix stringByAppendingString:cmd], ^NSDictionary *(NSDictionary *params) {
            __block NSDictionary *r = nil; NSDictionary *p = [params isKindOfClass:[NSDictionary class]] ? params : @{};
            void (^blk)(void) = ^{ @try { r = rr_handle(cmd, p); } @catch (id e) { rb_log(@"remote: %@ exception %@", cmd, e); r = rr_err(@"internal error, see rb.log"); } };
            if ([NSThread isMainThread]) blk(); else dispatch_sync(dispatch_get_main_queue(), blk);
            return r;
        }, @{ @"description": about[cmd], @"readOnly": @([cmd isEqual:@"state"]) });
    rb_log(@"remote: %lu commands registered", (unsigned long)about.count);
}
#else
static void rr_register(void *api) {}
#endif
