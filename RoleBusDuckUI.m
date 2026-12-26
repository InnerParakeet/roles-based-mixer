// RoleBusDuckUI (2026-12-26): the "Ducking" section in Final Cut's Audio inspector, on the mix of a role that can be ducked. #included after RoleBusDuck.m.
// Our own channel folder is put above the clip's effects; Final Cut draws it with its own controls. It neither saves nor undoes these rows:
// the values live in the project's store file (rbk_set), the rows only show them. Buttons use setSelector:andTarget: (setCallback: crashes on the click).
static NSMapTable *gKUI;            // mix clip (weak) -> { uid, choices, ch: { name: channel }, folder }
static NSHashTable *gKCtl;          // our row controllers on screen (weak)
static NSMapTable *gKStat;          // status text field (weak) -> uid
static NSString *gKTab; static id (*gKWrap)(void *, BOOL); static BOOL gKSync, gKPending; static double gKDue;
#define RBK_F 0x2000000008ULL
#define RBK_OFF 0x8000ULL
static void rbku_setD(id ch, double v) { ((void(*)(id,SEL,double,CMTime,unsigned))objc_msgSend)(ch, SEL_("setCurveDoubleValue:atTime:options:"), v, kCMTimeZero, 0u); }
static double rbku_d(id ch) { return ((double(*)(id,SEL,CMTime))objc_msgSend)(ch, SEL_("curveDoubleValueAtTime:"), kCMTimeZero); }
static BOOL rbku_b(id ch) { return ((BOOL(*)(id,SEL,CMTime))objc_msgSend)(ch, SEL_("curveBoolValueAtTime:"), kCMTimeZero); }
static void rbku_setB(id ch, BOOL v) { ((void(*)(id,SEL,BOOL,CMTime,unsigned))objc_msgSend)(ch, SEL_("setCurveBoolValue:atTime:options:"), v, kCMTimeZero, 0u); }
static int rbku_i(id ch) { return ((int(*)(id,SEL))objc_msgSend)(ch, SEL_("intValue")); }
static BOOL rbku_on(id f) { return !(((unsigned long long(*)(id,SEL))objc_msgSend)(f, SEL_("flags")) & RBK_OFF); }
// ---------- row controllers: Final Cut's own, made at run time only to be able to refresh them ----------
static IMP rbku_sup(id s, SEL c, IMP me) { Class k = object_getClass(s); while (k && class_getMethodImplementation(k, c) != me) k = class_getSuperclass(k); while (k && class_getMethodImplementation(k, c) == me) k = class_getSuperclass(k); return class_getMethodImplementation(k, c); }
static id rbku_init(id s, SEL c, void *ch, id ctx) { s = ((id(*)(id,SEL,void *,id))rbku_sup(s, c, (IMP)rbku_init))(s, c, ch, ctx); if (s) [gKCtl addObject:s]; return s; }
static id rbku_initSec(id s, SEL c, void *ch, id ctx) { s = ((id(*)(id,SEL,void *,id))rbku_sup(s, c, (IMP)rbku_initSec))(s, c, ch, ctx); if (s) { [gKCtl addObject:s]; @try { ((void(*)(id,SEL,id,id))objc_msgSend)(s, SEL_("useFormatForHUD:withSuffix:"), @"0.0%@", @" s"); } @catch (id e) {} } return s; }
static NSString *rbku_uidOf(void *oz) { id w = gKWrap && oz ? gKWrap(oz, NO) : nil; if (!w) return nil; for (id c in gKUI) { NSDictionary *u = [gKUI objectForKey:c]; for (NSString *k in u[@"ch"]) { id x = u[@"ch"][k]; if (x == w || ([x respondsToSelector:SEL_("ozChannel")] && ptr0(x, "ozChannel") == oz)) return u[@"uid"]; } } return nil; }
static id rbku_initAna(id s, SEL c, void *ch, id ctx) {      // Analysis row: status text + wand
    s = ((id(*)(id,SEL,void *,id))rbku_sup(s, c, (IMP)rbku_initAna))(s, c, ch, ctx); if (!s) return s;
    @try { NSMutableArray *q = [NSMutableArray arrayWithObject:msg0(s, "view")]; NSButton *b = nil; while (q.count && !b) { NSView *v = q[0]; [q removeObjectAtIndex:0]; if ([v isKindOfClass:[NSButton class]]) b = (NSButton *)v; [q addObjectsFromArray:v.subviews]; } if (!b) return s;
        b.title = @""; b.bordered = NO; b.image = [NSImage imageWithSystemSymbolName:@"wand.and.stars" accessibilityDescription:@"Analyze Again"]; b.imagePosition = NSImageOnly; b.toolTip = @"Listen to both mixes again and use the faders as they are now";
        NSView *p = b.superview; NSTextField *t = [NSTextField labelWithString:@""]; t.font = [NSFont systemFontOfSize:11]; t.textColor = [NSColor colorWithWhite:.7 alpha:1]; t.alignment = NSTextAlignmentRight; [p addSubview:t]; t.translatesAutoresizingMaskIntoConstraints = NO; b.translatesAutoresizingMaskIntoConstraints = NO;
        [NSLayoutConstraint activateConstraints:@[[b.trailingAnchor constraintEqualToAnchor:p.trailingAnchor constant:-46], [b.centerYAnchor constraintEqualToAnchor:p.centerYAnchor], [b.widthAnchor constraintEqualToConstant:18], [t.trailingAnchor constraintEqualToAnchor:b.leadingAnchor constant:-14], [t.centerYAnchor constraintEqualToAnchor:p.centerYAnchor]]];
        NSString *u = rbku_uidOf(ch); if (u) { [gKStat setObject:u forKey:t]; t.stringValue = rbk_status(rbm_root(), u); } } @catch (id e) { rb_log(@"duck ui: %@", e); }
    return s; }
static void rbku_noDim(id s, SEL c) { }      // Final Cut dims the header together with its section, and a dimmed checkbox could never be switched on again
static NSString *rbku_cls(NSString *sup, IMP init) {      // name of our subclass of a row controller
    static NSMutableDictionary *made; if (!made) made = [NSMutableDictionary dictionary]; NSString *key = [NSString stringWithFormat:@"%@%p", sup, init]; if (made[key]) return made[key]; Class S = NSClassFromString(sup); SEL is = SEL_("initWithChan:context:"); Method m = S ? class_getInstanceMethod(S, is) : NULL; if (!m) { rb_log(@"duck ui: no %@", sup); return nil; }
    NSString *n = rb_uniq([@"RBDuck" stringByAppendingString:sup]); Class k = objc_allocateClassPair(S, n.UTF8String, 0); class_addMethod(k, is, init, method_getTypeEncoding(m)); if ([sup isEqual:@"OZFolderLabelController"]) class_addMethod(k, SEL_("disable"), (IMP)rbku_noDim, "v@:"); objc_registerClassPair(k); return made[key] = n; }
// ---------- the section ----------
static id rbku_ch(NSString *cls, id parent, NSString *name, unsigned cid, NSMutableDictionary *into) {
    id c = ((id(*)(id,SEL,id,id,unsigned))objc_msgSend)([NSClassFromString(cls) alloc], SEL_("initWithParent:name:channelID:"), parent, name, cid); ((void(*)(id,SEL,unsigned long long))objc_msgSend)(c, SEL_("setFlags:"), RBK_F);
    if (![cls isEqual:@"CHChannelFolder"] && [c respondsToSelector:SEL_("setAllowsKeyframes:")]) ((void(*)(id,SEL,BOOL))objc_msgSend)(c, SEL_("setAllowsKeyframes:"), NO); if (c) into[name] = c; return c; }
static void rbku_param(id c, NSString *cls) { if (cls) ((void(*)(id,SEL,id))objc_msgSend)(c, SEL_("setParameterCtlrClassName:"), cls); }
static void rbku_range(id c, double lo, double hi, double max, double def) { const char *s[] = { "setMinCurveDoubleValue:", "setMinUIDoubleValue:", "setMaxUIDoubleValue:", "setMaxCurveDoubleValue:", "setDefaultCurveDoubleValue:" }; double v[] = { lo, lo, hi, max, def }; for (int i = 0; i < 5; i++) if ([c respondsToSelector:SEL_(s[i])]) ((void(*)(id,SEL,double))objc_msgSend)(c, SEL_(s[i]), v[i]); }
static const char kKUidKey;
static void rbku_hit(id self, SEL c, id num) {      // Final Cut passes the row's channel ID as a number, not the channel; one target per mix knows which mix
    NSString *uid = objc_getAssociatedObject(self, &kKUidKey), *n = [num respondsToSelector:SEL_("intValue")] && [num intValue] == 7 ? @"Volume Keyframes" : @"Analysis"; if (!uid) return;
    dispatch_async(dispatch_get_main_queue(), ^{ @try { if (!gEnabled) return; if ([n isEqual:@"Volume Keyframes"]) rb_log(@"duck: %@", rbk_convert(uid)); else if ([rbk_get(rbm_root(), uid)[@"on"] boolValue]) rbk_set(uid, @{ @"again": @YES }, @"Analyze Ducking"); else NSBeep(); } @catch (id e) { rb_log(@"duck ui: %@", e); } }); }
static id rbku_target(NSString *uid) {      // kept for good: the button does not retain its target
    static NSMutableDictionary *all; static Class k; if (!all) { all = [NSMutableDictionary dictionary]; NSString *n = rb_uniq(@"RBDuckHit"); k = objc_allocateClassPair([NSObject class], n.UTF8String, 0); class_addMethod(k, SEL_("rbDuckHit:"), (IMP)rbku_hit, "v@:@"); objc_registerClassPair(k); }
    id t = all[uid]; if (!t) { all[uid] = t = [k new]; objc_setAssociatedObject(t, &kKUidKey, uid, OBJC_ASSOCIATION_COPY_NONATOMIC); } return t; }
static void rbku_button(id c, NSString *title, NSString *uid) { ((void(*)(id,SEL,id))objc_msgSend)(c, SEL_("setButtonTitle:"), title); ((void(*)(id,SEL,SEL,id))objc_msgSend)(c, SEL_("setSelector:andTarget:"), SEL_("rbDuckHit:"), rbku_target(uid)); }
static void rbku_show(NSDictionary *u, NSDictionary *d) {      // settings -> rows
    NSDictionary *c = u[@"ch"]; BOOL was = gKSync; gKSync = YES; @try {
        BOOL on = [d[@"on"] boolValue]; id f = u[@"folder"]; if (rbku_on(f) != on) ((void(*)(id,SEL,unsigned long long))objc_msgSend)(f, on ? SEL_("resetFlag:") : SEL_("setFlag:"), RBK_OFF);
        NSUInteger i = [[u[@"choices"] valueForKey:@"uuid"] indexOfObject:d[@"under"] ?: @""]; if (i != NSNotFound && rbku_i(c[@"Duck Under"]) != (int)i) ((void(*)(id,SEL,int))objc_msgSend)(c[@"Duck Under"], SEL_("setIntValue:"), (int)i);
        NSDictionary *k = @{ @"Amount": @"amount", @"Fade Down": @"down", @"Fade Up": @"up", @"Bridge Pauses": @"bridge" }; for (NSString *n in k) if (fabs(rbku_d(c[n]) - [d[k[n]] doubleValue]) > 1e-4) rbku_setD(c[n], [d[k[n]] doubleValue]);
        if (rbku_b(c[@"Match Voice Level"]) != [d[@"follow"] boolValue]) rbku_setB(c[@"Match Voice Level"], [d[@"follow"] boolValue]);
    } @catch (id e) { rb_log(@"duck ui show: %@", e); } gKSync = was; }
static NSDictionary *rbku_make(id root, NSString *uid) {
    NSMutableDictionary *c = [NSMutableDictionary dictionary]; NSArray *ch = rbk_choices(root, uid); if (!ch.count) return nil; IMP pl = (IMP)rbku_init, sec = (IMP)rbku_initSec;
    id f = rbku_ch(@"CHChannelFolder", nil, @"Ducking", 0, c); ((void(*)(id,SEL,unsigned))objc_msgSend)(f, SEL_("setFolderFlag:"), 0x20000); NSString *hd = rbku_cls(@"OZFolderLabelController", pl); if (hd) ((void(*)(id,SEL,id))objc_msgSend)(f, SEL_("setLabelCtlrClassName:"), hd); ((void(*)(id,SEL,id))objc_msgSend)(f, SEL_("setInspectorCtlrClassName:"), @"OZFolderGroupController");
    id u = rbku_ch(@"CHChannelEnum", f, @"Duck Under", 1, c); ((void(*)(id,SEL,id))objc_msgSend)(u, SEL_("setStringsWithArray:"), [ch valueForKey:@"name"]); rbku_param(u, rbku_cls(@"OZChanEnumController", pl));
    id a = rbku_ch(@"CHChannelPercent", f, @"Amount", 2, c); rbku_range(a, 0, 1, 1, .4);
    id m = rbku_ch(@"CHChannelBool", f, @"Match Voice Level", 9, c); rbku_param(m, rbku_cls(@"OZChanBoolController", pl));
    id t = rbku_ch(@"CHChannelFolder", f, @"Timing", 3, c); ((void(*)(id,SEL,unsigned))objc_msgSend)(t, SEL_("setFolderFlag:"), 4);      /* starts folded */ NSArray *r = @[@[@"Fade Down", @5, @.8], @[@"Fade Up", @5, @1.2], @[@"Bridge Pauses", @10, @3]]; unsigned i = 4;
    for (NSArray *x in r) { id s = rbku_ch(@"CHChannelDouble", t, x[0], i++, c); rbku_range(s, i == 7 ? 0 : .1, [x[1] doubleValue], [x[1] doubleValue] * 2, [x[2] doubleValue]); rbku_param(s, rbku_cls(@"OZChanDoubleController", sec)); }
    id n = rbku_ch(@"CHChannelButton", f, @"Analysis", 8, c); rbku_button(n, @"Analyze", uid); rbku_param(n, rbku_cls(@"OZChanButtonController", (IMP)rbku_initAna));
    id v = rbku_ch(@"CHChannelButton", f, @"Volume Keyframes", 7, c); rbku_button(v, @"Convert", uid);
    return @{ @"uid": uid, @"choices": ch, @"ch": c, @"folder": f }; }
typedef id (*RBKIns)(id,SEL,id); static RBKIns gKIns;
static id rbku_channels(id self, SEL c, id ident) {
    id r = gKIns(self, c, ident); if (!gEnabled || !gKTab || ![ident isEqual:gKTab] || ![NSThread isMainThread] || !isBusClip(self)) return r;
    @try { id root = rbm_root(); NSString *uid = busKeyOfClip(self); if (!uid || rbm_clipFor(root, uid) != self || !rbk_canDuck(root, uid)) return r;
        NSDictionary *u = [gKUI objectForKey:self]; if (!u || ![u[@"uid"] isEqual:uid] || ![u[@"choices"] isEqual:rbk_choices(root, uid)]) { u = rbku_make(root, uid); if (!u) return r; [gKUI setObject:u forKey:self]; }
        rbku_show(u, rbk_get(root, uid)); NSMutableArray *m = [r mutableCopy] ?: [NSMutableArray array]; NSUInteger at = [m indexOfObjectIdenticalTo:msg0(msg0(self, "localAudioEffects"), "effectChannels")]; [m insertObject:u[@"folder"] atIndex:at == NSNotFound ? m.count : at]; return m;
    } @catch (id e) { rb_log(@"duck ui: %@", e); } return r; }
// ---------- rows -> settings: one undo step when the mouse is up ----------
static void rbku_read(void) {
    if (NSEvent.pressedMouseButtons || CACurrentMediaTime() < gKDue) { dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ rbku_read(); }); return; } gKPending = NO; id root = rbm_root(); if (!root || !gEnabled) return;
    for (id clip in [[gKUI keyEnumerator] allObjects]) { NSDictionary *u = [gKUI objectForKey:clip], *c = u[@"ch"]; NSString *uid = u[@"uid"]; if (!uid || rbm_clipFor(root, uid) != clip) continue; NSDictionary *d = rbk_get(root, uid); NSMutableDictionary *n = [NSMutableDictionary dictionary]; NSString *what = nil;
        BOOL on = rbku_on(u[@"folder"]); if (on != [d[@"on"] boolValue]) { n[@"on"] = @(on); what = on ? @"Turn On Ducking" : @"Turn Off Ducking"; }
        int i = rbku_i(c[@"Duck Under"]); NSArray *ch = u[@"choices"]; if (i >= 0 && i < (int)ch.count && ![ch[i][@"uuid"] isEqual:d[@"under"]]) { n[@"under"] = ch[i][@"uuid"]; what = what ?: @"Change Duck Under"; }
        NSArray *k = @[@[@"Amount", @"amount", @"Change Ducking Amount", @0, @1, @100], @[@"Fade Down", @"down", @"Change Ducking Timing", @.05, @10, @20], @[@"Fade Up", @"up", @"Change Ducking Timing", @.05, @10, @20], @[@"Bridge Pauses", @"bridge", @"Change Ducking Timing", @0, @20, @20]];
        for (NSArray *x in k) { double v = rbku_d(c[x[0]]); if (!isfinite(v)) continue; v = fmin([x[4] doubleValue], fmax([x[3] doubleValue], v)); v = round(v * [x[5] doubleValue]) / [x[5] doubleValue]; if (fabs(v - [d[x[1]] doubleValue]) > 1e-3) { n[x[1]] = @(v); what = what ?: x[2]; } }
        BOOL f = rbku_b(c[@"Match Voice Level"]); if (f != [d[@"follow"] boolValue]) { n[@"follow"] = @(f); what = what ?: @"Match Voice Level"; }
        if (n.count) rb_log(@"duck ui: %@ -> %@", what, rbk_set(uid, n, what)); rbku_refresh(uid); } }
static void rbku_touched(void *oz, double wait) {      // a value on its way (slider moving) waits for the final one
    if (gKSync || !gEnabled || !rbku_uidOf(oz)) return; gKDue = CACurrentMediaTime() + wait; if (gKPending) return; gKPending = YES; dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(.05 * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{ @try { rbku_read(); } @catch (id e) { gKPending = NO; rb_log(@"duck ui read: %@", e); } }); }
typedef void (*RBKV3)(id,SEL,id,void *,BOOL); typedef void (*RBKV2)(id,SEL,id,void *); static RBKV3 gKSet; static RBKV2 gKFl, gKCh;
static void rbku_didSet(id s, SEL c, id ctl, void *oz, BOOL fo) { gKSet(s, c, ctl, oz, fo); rbku_touched(oz, .6); }
static void rbku_didFlags(id s, SEL c, id ctl, void *oz) { gKFl(s, c, ctl, oz); rbku_touched(oz, .05); }
static void rbku_didChange(id s, SEL c, id ctl, void *oz) { gKCh(s, c, ctl, oz); rbku_touched(oz, .05); }
static void rbku_refresh(NSString *uid) {      // status text, and rows after an undo or a change made elsewhere
    if (!gKUI) return; id root = rbm_root(); if (!root) return;
    @try { for (NSTextField *t in [[gKStat keyEnumerator] allObjects]) if ([[gKStat objectForKey:t] isEqual:uid]) { NSString *s = rbk_status(root, uid); if (![t.stringValue isEqual:s]) t.stringValue = s; }
        BOOL moved = NO; for (id clip in [[gKUI keyEnumerator] allObjects]) { NSDictionary *u = [gKUI objectForKey:clip]; if (![u[@"uid"] isEqual:uid] || rbm_clipFor(root, uid) != clip) continue; NSDictionary *d = rbk_get(root, uid), *c = u[@"ch"]; if (gKPending) continue;
            NSUInteger i = [[u[@"choices"] valueForKey:@"uuid"] indexOfObject:d[@"under"] ?: @""];
            if (rbku_on(u[@"folder"]) != [d[@"on"] boolValue] || rbku_i(c[@"Duck Under"]) != (int)i || fabs(rbku_d(c[@"Amount"]) - [d[@"amount"] doubleValue]) > 1e-4 || fabs(rbku_d(c[@"Fade Down"]) - [d[@"down"] doubleValue]) > 1e-4 || fabs(rbku_d(c[@"Fade Up"]) - [d[@"up"] doubleValue]) > 1e-4 || fabs(rbku_d(c[@"Bridge Pauses"]) - [d[@"bridge"] doubleValue]) > 1e-4 || rbku_b(c[@"Match Voice Level"]) != [d[@"follow"] boolValue]) { rbku_show(u, d); moved = YES; } }
        if (moved) { BOOL w = gKSync; gKSync = YES; for (id k in gKCtl.allObjects) if ([k respondsToSelector:SEL_("update")]) ((void(*)(id,SEL))objc_msgSend)(k, SEL_("update")); gKSync = w; }
    } @catch (id e) { rb_log(@"duck ui refresh: %@", e); } }
static IMP rbku_swap(const char *cls, const char *sel, IMP n) { Class c = objc_getClass(cls); Method m = c ? class_getInstanceMethod(c, SEL_(sel)) : NULL; if (!m) { rb_log(@"duck ui: no %s %s", cls, sel); return NULL; } IMP o = method_getImplementation(m); if (!class_addMethod(c, SEL_(sel), n, method_getTypeEncoding(m))) method_setImplementation(m, n); return o; }
static void rbku_install(void) {
    if (gKUI) return; void **p = (void **)dlsym(RTLD_DEFAULT, "FFInspectorTabAudioChannelsModuleIdentifier"); gKTab = p ? (__bridge NSString *)(*p) : nil; gKWrap = (id(*)(void *, BOOL))dlsym(RTLD_DEFAULT, "CHChannelWrapperForOZChannel");
    if (!gKTab || !gKWrap || !NSClassFromString(@"OZFolderGroupController") || !NSClassFromString(@"CHChannelFolder") || !objc_getClass("FFInspectorModuleOZViewCtlrDelegate")) return;      // not loaded yet: tried again by the poll
    gKUI = [NSMapTable weakToStrongObjectsMapTable]; gKCtl = [NSHashTable weakObjectsHashTable]; gKStat = [NSMapTable weakToStrongObjectsMapTable]; const char *d = "FFInspectorModuleOZViewCtlrDelegate";
    gKSet = (RBKV3)rbku_swap(d, "_controller:didSetChannelValue:flagsOnly:", (IMP)rbku_didSet); gKFl = (RBKV2)rbku_swap(d, "controller:didSetChannelFlags:", (IMP)rbku_didFlags); gKCh = (RBKV2)rbku_swap(d, "controller:didChangeChannel:", (IMP)rbku_didChange);
    if (gKSet && gKFl && gKCh) gKIns = (RBKIns)rbku_swap("FFAnchoredCollection", "inspectableChannelsForIdentifier:", (IMP)rbku_channels); rb_log(@"duck: inspector section %@", gKIns ? @"installed" : @"NOT installed"); }
