// RoleBusMackie.m -- hardware control through CommandPost 3. Its DAW Bridge turns every surface CommandPost supports into one Mackie Control (MCU);
// the mixer drives that like a DAW would. By design it connects to CommandPost ONLY (installed + its own port name), never to other MIDI devices;
// test builds (ROLEBUS_TEST_ACCESSORS) accept any port, for the simulated surface.
// Included from RoleBus.m after RoleBusRemote.m; every edit goes through rr_handle, so undo, live level and arming are the same as there.
// Off until CommandPost is chosen in Splices > Roles Based Mixer > Control Surface (NSUserDefaults RBSurfaceName).
//
// Faders 1-8 = mixer strips in screen order without Master, fader 9 = Master. Bank buttons move 8 strips, Channel buttons 1.
// V-Pot = pan (press = centre), Rec / Solo / Mute = arm / solo / mute, Play, Stop and Undo do what they say.
// Select = the strip a single-fader device follows (CommandPost's "selected track"); also highlighted in the mixer pane. Picking a clip in the timeline or a name plate in the pane selects too.
#import <CoreMIDI/CoreMIDI.h>
__asm__(".linker_option \"-framework\", \"CoreMIDI\"");      // no extra flag needed wherever this is built

static NSString *const kMCKey = @"RBSurfaceName", *const kMCPort = @"CommandPost Mackie Control";
static MIDIClientRef gMCClient; static MIDIPortRef gMCIn, gMCOut; static MIDIEndpointRef gMCSrc, gMCDst;
static BOOL gMCOn, gMCOnline, gMCHasTouch, gMCShift; static uint8_t gMCDev = 0x14;
static CFAbsoluteTime gMCAt, gMCQueryT, gMCMeterT, gMCMsgT; static int gMCOffset, gMCCount; static NSString *gMCMsg;
typedef struct { int sent, raw; BOOL touch, block; CFAbsoluteTime sentT, moveT, panT; int ring; double pan; } MCSlot;
static MCSlot gMC[9]; static NSString *gMCUid[9], *gMCHeld[9], *gMCSel; static int gMCLed[128]; static BOOL gMCDigits; static char gMCLcd[112];

static void mc_send(const uint8_t *b, NSUInteger n) {
    if (!gMCDst || !gMCOut || n > 400) return;
    Byte buf[600]; MIDIPacketList *pl = (MIDIPacketList *)buf; MIDIPacket *p = MIDIPacketListInit(pl);
    p = MIDIPacketListAdd(pl, sizeof buf, p, 0, n, b); if (p) MIDISend(gMCOut, gMCDst, pl);
}
static void mc_3(int a, int b, int c) { uint8_t m[3] = { a, b & 0x7F, c & 0x7F }; mc_send(m, 3); }
static void mc_sysex(const uint8_t *body, NSUInteger n) {
    uint8_t m[300] = { 0xF0, 0, 0, 0x66, gMCDev }; if (n > 280) return; memcpy(m + 5, body, n); m[5 + n] = 0xF7; mc_send(m, n + 6);
}
static void mc_forget(void) {      // the surface knows nothing of our state: send everything again
    for (int i = 0; i < 9; i++) { gMC[i].sent = -1; gMC[i].ring = -1; } for (int i = 0; i < 128; i++) gMCLed[i] = -1; memset(gMCLcd, 0, sizeof gMCLcd); gMCDigits = NO;
}
static void mc_led(int note, int v) { if (gMCLed[note] != v) { gMCLed[note] = v; mc_3(0x90, note, v); } }
static void mc_query(void) { uint8_t q = 0; mc_sysex(&q, 1); gMCQueryT = CFAbsoluteTimeGetCurrent(); }
static void mc_online(NSString *how) { if (gMCOnline) return; gMCOnline = YES; CFAbsoluteTime now = CFAbsoluteTimeGetCurrent(); rb_log(@"surface: online (%@)", how);
    if ([how isEqual:@"first message"] && now - gMCAt > 2) return;      // it has our state already and somebody is using it: keep this message
    gMCAt = now; mc_forget(); }

// ---------- to the surface ----------
static void mc_lcd(const char want[112]) {      // only the changed run of each row
    for (int r = 0; r < 2; r++) {
        int a = -1, z = -1; for (int i = r * 56; i < r * 56 + 56; i++) if (want[i] != gMCLcd[i]) { if (a < 0) a = i; z = i; }
        if (a < 0) continue; uint8_t m[60] = { 0x12, a }; memcpy(m + 2, want + a, z - a + 1); mc_sysex(m, z - a + 3);
    }
    memcpy(gMCLcd, want, 112);
}
static void mc_put(char *l, int at, int width, NSString *s) {
    NSData *d = [s ?: @"" dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:YES]; const char *c = d.bytes;
    for (int i = 0; i < width && i < (int)d.length; i++) l[at + i] = c[i] >= 32 && c[i] < 127 ? c[i] : '?';
}
static NSString *mc_short(NSString *n) {        // "Dialogue" -> "Dialog", "Dialogue-1" -> "Dilg-1"
    NSMutableString *s = [n mutableCopy]; [s replaceOccurrencesOfString:@" " withString:@"" options:0 range:NSMakeRange(0, s.length)];
    NSCharacterSet *v = [NSCharacterSet characterSetWithCharactersInString:@"aeiou"];
    for (NSInteger i = (NSInteger)s.length - 1; i > 0 && s.length > 6; i--) if ([v characterIsMember:[s characterAtIndex:i]]) [s deleteCharactersInRange:NSMakeRange(i, 1)];
    if (s.length > 6) { NSRange d = [s rangeOfString:@"-" options:NSBackwardsSearch]; NSString *t = d.location != NSNotFound && s.length - d.location <= 3 ? [s substringFromIndex:d.location] : @""; return [[s substringToIndex:6 - t.length] stringByAppendingString:t]; }
    return s;
}
static void mc_endTouch(int i) { if (gMCHeld[i]) { NSString *u = gMCHeld[i]; gMCHeld[i] = nil; rr_handle(@"level", @{ @"strip": u, @"phase": @"end" }); } }
static void mc_bank(int to) {
    mc_forget();      // CommandPost's bridge drops what it knows of every strip on each bank or channel press, even at the edge
    if (to < 0) to = 0; if (to >= gMCCount) to = MAX(0, gMCCount - 1); if (to == gMCOffset) return;
    for (int i = 0; i < 8; i++) { if (gMC[i].touch) { mc_endTouch(i); gMC[i].block = YES; } gMC[i].sent = -1; }      // a held fader now belongs to another strip: wait for a new touch
    gMCOffset = to; rb_log(@"surface: strips from %d", to + 1);
}
static int mc_meter(double lin) { double d = lin > 0 ? 20 * log10(lin) : -200; if (d >= 0) return 14; if (d < -60) return 0; return d >= -20 ? (int)(12 + floor(d / 2.5) * 0.75) : (int)(6 - floor((-20 - d) / 8)); }
static NSArray *gMCStrips;      // uids of the strips (without Master) in screen order
static void mc_select(NSString *u) {
    if (!u || [u isEqual:gMCSel]) return;
    NSUInteger at = gMCStrips ? [gMCStrips indexOfObject:u] : NSNotFound; if (at != NSNotFound && ((int)at < gMCOffset || (int)at >= gMCOffset + 8)) mc_bank((int)at / 8 * 8);      // a single-fader surface can only follow a strip that is in the bank
    gMCSel = [u copy]; for (int n = 0x4A; n <= 0x4F; n++) gMCLed[n] = -1;      // the automation lights belong to the selected strip: report them again
    for (int i = 0; i < 8; i++) if ([gMCUid[i] isEqual:u]) { gMC[i].sent = -1; memset(gMCLcd + i * 7, 0, 7); memset(gMCLcd + 56 + i * 7, 0, 7); }      // name, value and fader again with the new Select light
}
static void mc_followTimeline(NSSet *have) {      // a clip picked in the timeline selects its subrole's (or role's) strip; a mix clip its own
    static NSString *last; id tl = activeTimeline(), x = nil; NSArray *sel = nil;
    if (bool0(tl, "hasSelection")) { x = msg0(tl, "selectedItems"); sel = [x isKindOfClass:[NSArray class]] ? x : [x respondsToSelector:@selector(allObjects)] ? [x allObjects] : nil; }
    NSString *sg = [NSString stringWithFormat:@"%lu %p", (unsigned long)sel.count, sel.firstObject]; if ([sg isEqual:last]) return; last = sg;
    for (id it in sel.count > 50 ? nil : sel) {
        NSString *u = nil;
        if (isBusClip(it)) u = isMasterClip(it) ? nil : busKeyOfClip(it);
        else for (id r in [msg0(it, "roles") copy]) { if (rbIsMixSubrole(r)) continue; NSString *a = uidOfRole(r), *m = mainUUIDOfRole(r); if (a && [have containsObject:a]) { u = a; break; } if (!u && m && [have containsObject:m]) u = m; }
        if (u && [have containsObject:u]) { mc_select(u); return; }
    }
}
static void mc_refresh(NSArray *order, NSDictionary *cur) {      // 20 times a second from rr_poll; order nil = nothing to mix here
    if (!gMCOn) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (!gMCOnline) { if (now - gMCQueryT > 5) { gMCDev = gMCDev == 0x14 ? 0x10 : 0x14; mc_query(); } if (now - gMCAt < 1.5) return; }      // surfaces that never answer the query still get the state
    char lcd[112]; memset(lcd, ' ', 112);
    NSMutableArray *st = [NSMutableArray array]; for (NSDictionary *s in order) if (![s[@"kind"] isEqual:@"master"]) [st addObject:s];
    gMCStrips = [st valueForKey:@"uid"]; gMCCount = (int)st.count; if (gMCOffset >= gMCCount) gMCOffset = 0;
    if (st.count) { static int tick; NSSet *have = [NSSet setWithArray:[st valueForKey:@"uid"]]; if (tick++ % 4 == 0) mc_followTimeline(have); if (![have containsObject:gMCSel]) mc_select(st[0][@"uid"]); }
    // First, because CommandPost ignores fader positions until these lamps say "pan" and "no flip".
    for (int n = 0x28; n <= 0x2D; n++) mc_led(n, n == 0x2A ? 0x7F : 0);               // V-Pots = pan
    mc_led(0x32, 0); mc_led(0x33, 0);                                                 // no flip, no global view: faders are strip levels
    if (!gMCDigits) { gMCDigits = YES; mc_3(0xB0, 0x4B, 'P' & 0x3F); mc_3(0xB0, 0x4A, 'N' & 0x3F); }
    BOOL playing = rr_playing(), meters = playing && now - gMCMeterT > 0.1; if (meters) gMCMeterT = now;
    static BOOL wasPlaying; if (wasPlaying && !playing) for (int i = 0; i < 8; i++) { uint8_t d[2] = { 0xD0, i << 4 }; mc_send(d, 2); } wasPlaying = playing;      // stopped: meters to zero
    for (int i = 0; i < 9; i++) {
        NSDictionary *s = i == 8 ? order.firstObject : gMCOffset + i < gMCCount ? st[gMCOffset + i] : nil; NSString *u = s[@"uid"]; NSDictionary *v = u ? cur[u] : nil; MCSlot *m = &gMC[i];
        if (!(u == gMCUid[i] || [u isEqual:gMCUid[i]])) { if (m->touch) { mc_endTouch(i); m->block = YES; } gMCUid[i] = u; m->sent = -1; m->pan = [v[@"pan"] doubleValue]; m->panT = 0; }
        int want = v ? (int)lround([v[@"position"] doubleValue] * 16383) : 0;
        if (order && !m->touch && ![v[@"moving"] boolValue] && now - m->moveT > 0.5 && (m->sent < 0 || abs(want - m->sent) >= 16)) {
            m->sent = want; if (abs(want - m->raw) > 48) m->sentT = now; mc_3(0xE0 | i, want & 0x7F, want >> 7); }
        if (i == 8) continue;
        mc_led(i, [v[@"arm"] boolValue] ? 0x7F : 0); mc_led(8 + i, [v[@"solo"] boolValue] ? 0x7F : [v[@"soloImplied"] boolValue] ? 1 : 0); mc_led(16 + i, [v[@"mute"] boolValue] ? 0x7F : [v[@"muteImplied"] boolValue] ? 1 : 0);      // 1 = blinking: follows its role or Master
        mc_led(24 + i, u && [u isEqual:gMCSel] ? 0x7F : 0);
        double pan = [v[@"pan"] doubleValue]; if (v && fabs(pan - m->pan) > 0.05) { m->pan = pan; m->panT = now; }
        int ring = v ? (6 + (int)lround(pan / 20)) | (fabs(pan) < 0.05 ? 0x40 : 0) : 0; if (ring != m->ring) { m->ring = ring; mc_3(0xB0, 0x30 + i, ring); }
        if (v) {
            mc_put(lcd, i * 7, 6, mc_short(s[@"name"])); double dB = [v[@"levelDB"] doubleValue];
            mc_put(lcd, 56 + i * 7, 6, m->panT && now - m->panT < 1.5 ? (fabs(pan) < 0.5 ? @"C" : [NSString stringWithFormat:@"%@%.0f", pan < 0 ? @"L" : @"R", fabs(pan)]) : dB <= -99 ? @"-inf" : [NSString stringWithFormat:@"%.1f", fabs(dB) < 0.05 ? 0.0 : dB]);
            if (meters) { RBBus *b = [RBBus busForUID:u]; uint8_t d[2] = { 0xD0, i << 4 | mc_meter(b.meterPeak) }; mc_send(d, 2); }
        }
    }
    // The whole panel is reported, also what is always off here: a surface (CommandPost's bridge) can only trust "stopped" or "not writing automation" when it was told.
    BOOL armed = NO; for (NSDictionary *v in cur.allValues) if ([v isKindOfClass:[NSDictionary class]] && [v[@"arm"] boolValue]) armed = YES;
    mc_led(0x5B, 0); mc_led(0x5C, 0); mc_led(0x5F, 0); mc_led(0x5E, playing ? 0x7F : 0); mc_led(0x5D, playing ? 0 : 0x7F);
    for (int n = 0x4A; n <= 0x4F; n++) mc_led(n, n == 0x4D && armed ? 0x7F : 0);      // automation: Touch = a strip is armed
    if (!order) { memset(lcd, ' ', 112); mc_put(lcd, 0, 55, @"Roles Based Mixer"); mc_put(lcd, 56, 55, rr_blocked()); }
    else if (gMCMsg && now - gMCMsgT < 2) { memset(lcd + 56, ' ', 56); mc_put(lcd, 56, 55, gMCMsg); }
    mc_lcd(lcd);
}

// ---------- from the surface (main thread) ----------
static BOOL mc_do(NSString *cmd, NSDictionary *p) {
    NSDictionary *r = rr_handle(cmd, p); if ([r[@"ok"] boolValue]) return YES;
    gMCMsg = [r[@"error"] description]; gMCMsgT = CFAbsoluteTimeGetCurrent(); rb_log(@"surface: %@ refused: %@", cmd, gMCMsg); return NO;
}
static void mc_fader(int i, int raw) {
    MCSlot *m = &gMC[i]; CFAbsoluteTime now = CFAbsoluteTimeGetCurrent(); NSString *u = gMCUid[i]; m->raw = raw;
    if (!u || m->block || rr_blocked()) { if (!m->touch && now - m->sentT > 1) m->sent = -1; return; }
    if (!m->touch) {      // nobody holds it: motor noise, or a surface without touch sensing
        if (gMCHasTouch || now - gMCAt < 2 || now - m->sentT < 0.4 || abs(raw - m->sent) <= 16) return;
    }
    double pos = raw / 16383.0, unity = rr_dbToPos(0);
    NSMutableDictionary *p = [NSMutableDictionary dictionaryWithObject:u forKey:@"strip"];
    if (fabs(pos - unity) < 0.004) p[@"dB"] = @0; else p[@"position"] = @(pos);      // 0 dB is easy to hit
    if (m->touch) { p[@"phase"] = @"move"; gMCHeld[i] = u; }
    m->moveT = now; m->sent = -1; mc_do(@"level", p);
}
static void mc_play(BOOL on) { if (rr_playing() != on && gRRHave && gRR.callMethod) gRR.callMethod(@{ @"method": @"playback.action", @"params": @{ @"action": @"playPause" } }); }
static void mc_note(int n, BOOL on) {
    if (n >= 0x68 && n <= 0x70) {
        int i = n - 0x68; MCSlot *m = &gMC[i]; gMCHasTouch = YES;
        if (on) { m->touch = YES; m->block = NO; if (gMCUid[i] && !rr_blocked()) { gMCHeld[i] = gMCUid[i]; rr_handle(@"level", @{ @"strip": gMCUid[i], @"phase": @"begin" }); } }
        else { m->touch = NO; m->block = NO; m->sent = -1; m->moveT = 0; mc_endTouch(i); }      // sent = -1: the motor must be told to hold the new position
        return;
    }
    if (n == 0x46) { gMCShift = on; return; }
    if (!on || gMCShift) return;      // Shift + Rec is Input Monitor in CommandPost, not arm
    if (n < 0x18) { NSString *u = gMCUid[n & 7]; if (u) mc_do(n < 8 ? @"arm" : n < 16 ? @"solo" : @"mute", @{ @"strip": u }); }
    else if (n < 0x20) { NSString *u = gMCUid[n & 7]; if (u && ![u isEqual:gMCSel]) { mc_select(u); if (gRBXMixView) ((void(*)(id,SEL,id))objc_msgSend)(gRBXMixView, @selector(pinSel:), u); } }
    else if (n < 0x28) { NSString *u = gMCUid[n & 7]; if (u) mc_do(@"pan", @{ @"strip": u, @"pan": @0 }); }
    else if ((n >= 0x28 && n <= 0x2D) || n == 0x32) mc_forget();      // assignment / flip: the mode stays, say so again
    else if (n == 0x2E) mc_bank(gMCOffset - 8); else if (n == 0x2F) mc_bank(gMCOffset + 8 < gMCCount ? gMCOffset + 8 : gMCOffset);
    else if (n == 0x30) mc_bank(gMCOffset - 1); else if (n == 0x31) mc_bank(gMCOffset + 1);
    else if (n == 0x5E) mc_play(YES); else if (n == 0x5D) mc_play(NO);
    else if (n == 0x51 && !rr_blocked()) { rr_closeGroup(YES); [RBBusModel undo]; }
}
static void mc_sys(NSData *d) {
    const uint8_t *b = d.bytes; if (d.length < 7 || b[1] || b[2] || b[3] != 0x66) return;
    int cmd = b[5]; rb_log(@"surface: sysex %02x from device %02x, %lu bytes", cmd, b[4], (unsigned long)d.length); gMCDev = b[4];
    if (cmd == 0x01 && d.length >= 18) {       // Host Connection Query: serial (7) + challenge (4) -> reply, as in the Logic Control MIDI specification
        const uint8_t *l = b + 13; uint8_t r[12] = { 0x02 }; memcpy(r + 1, b + 6, 7);
        r[8] = 0x7F & (l[0] + (l[1] ^ 0x0A) - l[3]); r[9] = 0x7F & ((l[2] >> 4) ^ (l[0] + l[3])); r[10] = 0x7F & ((l[3] - (l[2] << 2)) ^ (l[0] | l[1])); r[11] = 0x7F & (l[1] - l[2] + (0xF0 ^ (l[3] << 4)));
        mc_sysex(r, 12); gMCOnline = NO; mc_online(@"challenge answered");
    } else if (cmd == 0x03) { gMCOnline = NO; mc_online(@"confirmed"); }
}
static NSMutableArray *gMCQ; static NSMutableData *gMCSx; static os_unfair_lock gMCLock = OS_UNFAIR_LOCK_INIT; static BOOL gMCPosted;
static void mc_drain(void) {
    os_unfair_lock_lock(&gMCLock); NSArray *q = gMCQ; gMCQ = nil; gMCPosted = NO; os_unfair_lock_unlock(&gMCLock);
    if (!gMCOn) return;
    for (NSData *d in q) @try {
        const uint8_t *b = d.bytes; if (b[0] == 0xF0) { mc_sys(d); continue; }
        mc_online(@"first message"); int t = b[0] & 0xF0, c = b[0] & 0x0F;
        if (t == 0xE0 && c < 9) mc_fader(c, b[1] | b[2] << 7);
        else if (t == 0x90 || t == 0x80) mc_note(b[1], t == 0x90 && b[2] > 0);
        else if (t == 0xB0 && b[1] >= 0x10 && b[1] < 0x18 && !rr_blocked()) { NSString *u = gMCUid[b[1] & 7]; int k = b[2] & 0x3F; if (u && k) mc_do(@"pan", @{ @"strip": u, @"delta": @((b[2] & 0x40 ? -2 : 2) * k) }); }
    } @catch (id e) { rb_log(@"surface: input exception %@", e); }
}
static void mc_push(NSData *d) {      // CoreMIDI thread; several positions of one fader waiting = keep the newest
    const uint8_t *b = d.bytes; os_unfair_lock_lock(&gMCLock);
    if (!gMCQ) gMCQ = [NSMutableArray array];
    NSData *l = gMCQ.lastObject; if ((b[0] & 0xF0) == 0xE0 && l && ((const uint8_t *)l.bytes)[0] == b[0]) [gMCQ removeLastObject];
    if (gMCQ.count < 2000) [gMCQ addObject:d];
    BOOL post = !gMCPosted; gMCPosted = YES; os_unfair_lock_unlock(&gMCLock);
    if (post) dispatch_async(dispatch_get_main_queue(), ^{ mc_drain(); });
}
static void mc_bytes(const uint8_t *b, NSUInteger n) {
    static uint8_t msg[3]; static int have, need;
    for (NSUInteger i = 0; i < n; i++) {
        uint8_t x = b[i]; if (x >= 0xF8) continue;
        if (x == 0xF0) { gMCSx = [NSMutableData dataWithBytes:&x length:1]; have = 0; continue; }
        if (gMCSx) { if (x < 0x80 || x == 0xF7) { [gMCSx appendBytes:&x length:1]; if (x == 0xF7) { mc_push([gMCSx copy]); gMCSx = nil; } else if (gMCSx.length > 1024) gMCSx = nil; continue; } gMCSx = nil; }
        if (x & 0x80) { msg[0] = x; have = 1; need = (x & 0xE0) == 0xC0 ? 2 : x >= 0xF0 ? 0 : 3; continue; }
        if (!have || !need) continue; msg[have++] = x; if (have == need) { if (need == 3) mc_push([NSData dataWithBytes:msg length:3]); have = 1; }
    }
}

// ---------- ports ----------
static NSString *mc_name(MIDIEndpointRef e) { CFStringRef s = NULL; MIDIObjectGetStringProperty(e, kMIDIPropertyDisplayName, &s); return s ? CFBridgingRelease(s) : nil; }
static MIDIEndpointRef mc_find(NSString *name, BOOL src) { ItemCount n = src ? MIDIGetNumberOfSources() : MIDIGetNumberOfDestinations(); for (ItemCount i = 0; i < n; i++) { MIDIEndpointRef e = src ? MIDIGetSource(i) : MIDIGetDestination(i); if ([mc_name(e) isEqual:name]) return e; } return 0; }
static BOOL mc_haveCP(void) { return [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:@"com.latenitefilms.CommandPost"] != nil; }
static NSString *mc_chosen(void) {
    NSString *s = [[NSUserDefaults standardUserDefaults] stringForKey:kMCKey]; if (!s.length) return nil;
#ifdef ROLEBUS_TEST_ACCESSORS
    return s;
#else
    return [s isEqual:kMCPort] && mc_haveCP() ? s : nil;      // anything else (1.2.0 could store another device) counts as Off
#endif
}
static void mc_drop(BOOL tell) {
    if (!gMCOn) return;
    for (int i = 0; i < 9; i++) { mc_endTouch(i); gMC[i].touch = NO; gMCUid[i] = nil; }
    if (tell) { for (int i = 0; i < 128; i++) if (gMCLed[i] > 0) mc_led(i, 0); char l[112]; memset(l, ' ', 112); mc_lcd(l); }
    if (gMCSrc) MIDIPortDisconnectSource(gMCIn, gMCSrc); gMCSrc = gMCDst = 0; gMCOn = gMCOnline = NO; rb_log(@"surface: disconnected");
}
static void mc_connect(void) {      // (re)connect to the chosen surface; called at launch, from the menu and when MIDI devices come and go
    NSString *want = mc_chosen(); if (!want && !gMCOn) return;
    if (want && !gMCClient) {
        MIDIClientCreateWithBlock(CFSTR("Roles Based Mixer"), &gMCClient, ^(const MIDINotification *n) { if (n->messageID == kMIDIMsgSetupChanged) dispatch_async(dispatch_get_main_queue(), ^{ mc_connect(); }); });
        MIDIInputPortCreateWithBlock(gMCClient, CFSTR("In"), &gMCIn, ^(const MIDIPacketList *pl, void *ref) { const MIDIPacket *p = pl->packet; for (UInt32 i = 0; i < pl->numPackets; i++) { mc_bytes(p->data, p->length); p = MIDIPacketNext(p); } });
        MIDIOutputPortCreate(gMCClient, CFSTR("Out"), &gMCOut);
        if (!gMCClient || !gMCIn || !gMCOut) { rb_log(@"surface: CoreMIDI is not available"); return; }
    }
    MIDIEndpointRef s = want ? mc_find(want, YES) : 0, d = want ? mc_find(want, NO) : 0;
    if (gMCOn && s == gMCSrc && d == gMCDst) return;
    mc_drop(NO);
    if (!s) { if (want) rb_log(@"surface: '%@' is not connected", want); return; }
    gMCSrc = s; gMCDst = d; gMCHasTouch = gMCShift = NO; gMCDev = 0x14; gMCOffset = 0; gMCAt = CFAbsoluteTimeGetCurrent(); mc_forget();
    for (int i = 0; i < 9; i++) { gMC[i].raw = 0; gMC[i].sentT = gMC[i].moveT = 0; gMC[i].block = NO; }
    MIDIPortConnectSource(gMCIn, s, NULL); gMCOn = YES; rb_log(@"surface: '%@' opened%@", want, d ? @"" : @" (no output port: controls work, no feedback)");
    mc_query(); rr_startTimer();
}
static void mc_choose(NSString *name) {
    NSUserDefaults *u = [NSUserDefaults standardUserDefaults];
    if (name) [u setObject:name forKey:kMCKey]; else [u removeObjectForKey:kMCKey];
    if (gMCOn) mc_drop(YES); mc_connect();
}

// ---------- menu: Splices > Roles Based Mixer > Control Surface ----------
static void mc_menuPick(id self, SEL _cmd, NSMenuItem *it) { NSString *n = it.representedObject; dispatch_async(dispatch_get_main_queue(), ^{ mc_choose(n); }); }
static void mc_menuUpdate(id self, SEL _cmd, NSMenu *m) {
    [m removeAllItems]; NSString *cur = mc_chosen(); BOOL have = mc_haveCP(), port = have && mc_find(kMCPort, YES);
    NSMenuItem *(^add)(NSString *, NSString *, BOOL) = ^NSMenuItem *(NSString *t, NSString *v, BOOL on) { NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:t action:on ? SEL_("rbSurface:") : nil keyEquivalent:@""]; it.target = self; it.representedObject = v; it.state = v == cur || [v isEqual:cur] ? NSControlStateValueOn : NSControlStateValueOff; [m addItem:it]; return it; };
    add(@"Off", nil, YES); add(@"CommandPost", kMCPort, have);
#ifdef ROLEBUS_TEST_ACCESSORS
    ItemCount n = MIDIGetNumberOfSources(); for (ItemCount i = 0; i < n; i++) { NSString *s = mc_name(MIDIGetSource(i)); if (s && ![s isEqual:kMCPort]) add(s, s, YES); }
#endif
    if (!port) { [m addItem:[NSMenuItem separatorItem]]; [m addItem:[[NSMenuItem alloc] initWithTitle:have ? @"Turn on the DAW Bridge in CommandPost" : @"Needs CommandPost 3" action:nil keyEquivalent:@""]]; }
}
static NSMenuItem *mc_menuItem(void) {
    static id del; if (!del) { NSString *cn = rb_uniq(@"RBSurfaceMenu"); Class c = objc_allocateClassPair([NSObject class], cn.UTF8String, 0); class_addMethod(c, SEL_("menuNeedsUpdate:"), (IMP)mc_menuUpdate, "v@:@"); class_addMethod(c, SEL_("rbSurface:"), (IMP)mc_menuPick, "v@:@"); objc_registerClassPair(c); del = [c new]; }
    NSMenu *m = [[NSMenu alloc] initWithTitle:@"Control Surface"]; m.delegate = del; NSMenuItem *it = [[NSMenuItem alloc] initWithTitle:@"Control Surface" action:nil keyEquivalent:@""]; it.submenu = m;
    it.toolTip = @"Hardware faders through CommandPost 3 (its DAW Bridge must be on)."; return it;
}
#ifdef ROLEBUS_TEST_ACCESSORS
static NSString *mc_tChoose(id s, SEL c, NSString *n) { return RBM_ON_MAIN(({ mc_choose(n.length ? n : nil); [NSString stringWithFormat:@"on=%d online=%d", gMCOn, gMCOnline]; })); }
static NSString *mc_tStatus(id s, SEL c) { return RBM_ON_MAIN(({ NSMutableString *o = [NSMutableString stringWithFormat:@"chosen=%@ on=%d online=%d touch=%d offset=%d count=%d\n", mc_chosen(), gMCOn, gMCOnline, gMCHasTouch, gMCOffset, gMCCount]; for (ItemCount i = 0; i < MIDIGetNumberOfSources(); i++) [o appendFormat:@"src %@\n", mc_name(MIDIGetSource(i))]; for (ItemCount i = 0; i < MIDIGetNumberOfDestinations(); i++) [o appendFormat:@"dst %@\n", mc_name(MIDIGetDestination(i))]; o; })); }
#endif
