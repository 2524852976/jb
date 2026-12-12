// Coconut — ProMotion (120Hz) enabler.
//
// iOS keeps an app's frame duration at 1/60 unless the main bundle reports
// CADisableMinimumFrameDurationOnPhone = YES. Apps that never set it cannot ask
// CoreAnimation for more than 60Hz. This dylib makes the main bundle report it,
// through both APIs a framework may read it with.

#import <Foundation/Foundation.h>
#import <UIKit/UIKit.h>
#import <QuartzCore/QuartzCore.h>
#import <os/log.h>
#import <dlfcn.h>
#import <objc/runtime.h>

#ifndef APELIN_PACKAGE_ID
#define APELIN_PACKAGE_ID "local.apelin.coconut"
#endif
#ifndef APELIN_BUILD_ID
#define APELIN_BUILD_ID "dev"
#endif

static NSString *const kFrameDurationKey = @"CADisableMinimumFrameDurationOnPhone";

static os_log_t CoconutLog(void) {
    static os_log_t log;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        log = os_log_create(APELIN_PACKAGE_ID, "core");
    });
    return log;
}

#pragma mark - Hooking helpers

static void *CoconutFindSymbol(const char *name) {
    void *symbol = dlsym(RTLD_DEFAULT, name);
    if (symbol)
        return symbol;
    static void *handle;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        handle = dlopen("libsubstrate.dylib", RTLD_NOW);
        if (!handle)
            handle = dlopen("libellekit.dylib", RTLD_NOW);
    });
    return handle ? dlsym(handle, name) : NULL;
}

#pragma mark - Bundle key spoofing

typedef void (*HookMessageExT)(Class, SEL, IMP, IMP *);
typedef void (*HookFunctionT)(void *, void *, void **);

static id (*orig_objectForInfoDictionaryKey)(id, SEL, id);
static CFTypeRef (*orig_cfBundleGetValueForInfoDictionaryKey)(CFBundleRef, CFStringRef);

static BOOL CoconutKeyMatches(id key) {
    if ([key isKindOfClass:[NSString class]])
        return [(NSString *)key isEqualToString:kFrameDurationKey];
    if (CFGetTypeID((CFTypeRef)key) == CFStringGetTypeID())
        return CFStringCompare((CFStringRef)key, (__bridge CFStringRef)kFrameDurationKey, 0) == kCFCompareEqualTo;
    return NO;
}

static void CoconutNoteSpoofed(CFTypeRef previous) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        os_log(CoconutLog(), "main bundle reports 120Hz allowed (was %{public}s)",
               previous ? "set" : "unset");
    });
}

static id coconut_objectForInfoDictionaryKey(id self, SEL _cmd, id key) {
    id value = orig_objectForInfoDictionaryKey(self, _cmd, key);
    if (value || !CoconutKeyMatches(key) || self != [NSBundle mainBundle])
        return value;
    CoconutNoteSpoofed(NULL);
    return @YES;
}

static CFTypeRef coconut_cfBundleGetValueForInfoDictionaryKey(CFBundleRef bundle, CFStringRef key) {
    CFTypeRef value = orig_cfBundleGetValueForInfoDictionaryKey(bundle, key);
    if (value || !CoconutKeyMatches((__bridge id)key) || bundle != CFBundleGetMainBundle())
        return value;
    CoconutNoteSpoofed(NULL);
    return kCFBooleanTrue;
}

static void CoconutInstallBundleHooks(void) {
    id (*oldIMP)(id, SEL, id) = NULL;
    HookMessageExT hookMessageEx = (HookMessageExT)CoconutFindSymbol("MSHookMessageEx");
    if (hookMessageEx)
        hookMessageEx(objc_getClass("NSBundle"), @selector(objectForInfoDictionaryKey:),
                      (IMP)coconut_objectForInfoDictionaryKey, (IMP *)&oldIMP);
    if (!oldIMP) {
        Method method = class_getInstanceMethod(objc_getClass("NSBundle"), @selector(objectForInfoDictionaryKey:));
        if (method) {
            oldIMP = (id (*)(id, SEL, id))method_getImplementation(method);
            method_setImplementation(method, (IMP)coconut_objectForInfoDictionaryKey);
        }
    }
    orig_objectForInfoDictionaryKey = oldIMP;
    os_log(CoconutLog(), "NSBundle hook %{public}s", oldIMP ? "installed" : "failed");

    HookFunctionT hookFunction = (HookFunctionT)CoconutFindSymbol("MSHookFunction");
    if (hookFunction) {
        void *target = CoconutFindSymbol("CFBundleGetValueForInfoDictionaryKey");
        if (target) {
            hookFunction(target, (void *)coconut_cfBundleGetValueForInfoDictionaryKey,
                         (void **)&orig_cfBundleGetValueForInfoDictionaryKey);
            os_log(CoconutLog(), "CFBundleGetValueForInfoDictionaryKey hook installed");
        } else {
            os_log(CoconutLog(), "CFBundleGetValueForInfoDictionaryKey not found");
        }
    } else {
        os_log(CoconutLog(), "MSHookFunction not available");
    }
}

static void CoconutProbeBundleValue(void) {
    NSBundle *bundle = [NSBundle mainBundle];
    id fromNSBundle = [bundle objectForInfoDictionaryKey:kFrameDurationKey];
    CFTypeRef fromCF = CFBundleGetValueForInfoDictionaryKey(CFBundleGetMainBundle(),
                                                           (__bridge CFStringRef)kFrameDurationKey);
    os_log(CoconutLog(), "bundle value now: NSBundle=%{public}s CFBundle=%{public}s",
           fromNSBundle ? "YES" : "nil", fromCF ? "YES" : "nil");
}

#pragma mark - Frame probe (proof, not behaviour)

// Measures how many display-link callbacks this process actually gets while
// asking for 120Hz: ~120 means it may render at 120Hz, ~60 means
// CoreAnimation still holds it at 60.
@interface CoconutProbe : NSObject
@property (nonatomic, assign) NSInteger frames;
@property (nonatomic, strong) CADisplayLink *link;
@end

@implementation CoconutProbe
- (void)tick:(CADisplayLink *)link {
    self.frames += 1;
}
@end

static CoconutProbe *gProbe;

static void CoconutMeasureFrameRate(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{ CoconutMeasureFrameRate(); });
        return;
    }
    if (gProbe)
        return;
    gProbe = [CoconutProbe new];
    CADisplayLink *link = [CADisplayLink displayLinkWithTarget:gProbe selector:@selector(tick:)];
    link.preferredFrameRateRange = CAFrameRateRangeMake(80.0, 120.0, 120.0);
    [link addToRunLoop:[NSRunLoop mainRunLoop] forMode:NSRunLoopCommonModes];
    gProbe.link = link;

    UIWindow *window = nil;
    for (UIScene *scene in [UIApplication sharedApplication].connectedScenes) {
        if (![scene isKindOfClass:[UIWindowScene class]])
            continue;
        for (UIWindow *candidate in ((UIWindowScene *)scene).windows) {
            if (candidate.isKeyWindow) {
                window = candidate;
                break;
            }
        }
        if (window)
            break;
    }
    if (window) {
        CABasicAnimation *animation = [CABasicAnimation animationWithKeyPath:@"opacity"];
        animation.fromValue = @1.0;
        animation.toValue = @0.99;
        animation.duration = 1.0 / 120.0;
        animation.autoreverses = YES;
        animation.repeatCount = HUGE_VALF;
        animation.removedOnCompletion = NO;
        [window.layer addAnimation:animation forKey:@"coconutFrameProbe"];
    }

    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(2 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        [link invalidate];
        if (window)
            [window.layer removeAnimationForKey:@"coconutFrameProbe"];
        NSInteger frames = gProbe.frames;
        os_log(CoconutLog(), "frame probe %{public}s: %ld callbacks in 2s (%.0f fps)",
               getprogname(), (long)frames, frames / 2.0);
        gProbe.link = nil;
        gProbe = nil;
    });
}

#pragma mark - Entry point

__attribute__((constructor)) static void CoconutInit(void) {
    os_log(CoconutLog(), "ApelinLoaded %{public}s", APELIN_BUILD_ID);
    os_log(CoconutLog(), "bundle plist before: %{public}s",
           [[NSBundle mainBundle] objectForInfoDictionaryKey:kFrameDurationKey] ? "set" : "unset");
    CoconutInstallBundleHooks();
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        CoconutProbeBundleValue();
        CoconutMeasureFrameRate();
    });
}
