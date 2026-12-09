// Liquid Glass: crystal-clear native glass over Facebook's main chrome.
//
// The look is iOS 27 Liquid Glass exactly as the user approved it: fully
// see-through, no tint and no haze, only a delicate refraction at the edges.
// Every surface below is one plain UIGlassEffect with the host's own solid
// fill cleared, so what shows through the glass is the real content behind
// it. Fills are cleared wherever they live, not just on the host: Facebook
// paints its dark-mode chrome through inner fill views and layer fills, so
// every opaque solid fill under a glassed chrome surface is saved and
// cleared (and restored when the toggle goes off). That is what keeps the
// glass crystal-clear instead of a flat grey slab. The bottom tab bar
// already has its own glass (FBPChromeHooks) and is not touched here.
//
// Surfaces, each independent so one missing view costs only that surface:
//   - top bar (FBNavigationBar / FBMovableNavigationBarView): the bar
//     background itself is NOT glassed (no liquid header, as the user
//     asked); its icon buttons share one floating capsule, icons side by
//     side, instead of one round pane per button
//   - composer pill ("Bạn đang nghĩ gì?" / "What's on your mind?")
//   - story cards in the feed's story tray
//   - post action bar (Thích / Bình luận / Chia sẻ as glass pills) and the
//     post card itself
//   - comment sheet: the sheet panel, each comment bubble, the input bar
//
// Everything is gated by one Appearance toggle (FBPKeyLiquidGlass, off by
// default). Glass views never take touches (userInteractionEnabled = NO).
// Where the surface's fill is a solid background behind the content the
// glass sits behind the content; where the surface is a photo (story cards,
// post cards) the glass sits on top of the photo, which is the background
// it refracts. If a surface's view is not found the code skips it silently.
// On iOS below 26 there is no UIGlassEffect class and nothing is applied.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/message.h>
#import <objc/runtime.h>

#pragma mark - Tags

// One tag per surface, so a repeated layout pass finds the pane it already
// placed instead of stacking another one. Base 0x46424C00 ("FBGL"), in the
// same family as the tab bar glass tag 0x46424C47.
static const NSInteger kFBPLGTagTopBar = 0x46424C01;
static const NSInteger kFBPLGTagTopBarButton = 0x46424C02;
// One shared capsule pane holding a whole cluster of top-bar buttons, in
// the style the user approved: a single floating pill with the icons side
// by side, instead of one round pane per button.
static const NSInteger kFBPLGTagTopBarCluster = 0x46424C0B;
static const NSInteger kFBPLGTagComposer = 0x46424C03;
static const NSInteger kFBPLGTagStoryCard = 0x46424C04;
static const NSInteger kFBPLGTagActionBar = 0x46424C05;
static const NSInteger kFBPLGTagActionButton = 0x46424C06;
static const NSInteger kFBPLGTagPostCard = 0x46424C07;
static const NSInteger kFBPLGTagCommentSheet = 0x46424C08;
static const NSInteger kFBPLGTagCommentBubble = 0x46424C09;
static const NSInteger kFBPLGTagCommentInput = 0x46424C0A;
// The container view carrying one shared top-bar capsule. It is a plain
// transparent UIView in the bar, sized to the union of the buttons'
// frames, so the capsule does not depend on the buttons sharing a tight
// container (on the feed bar they do not).
static const NSInteger kFBPLGTagTopBarClusterContainer = 0x46424C0C;

// Corner-radius sentinels for FBPApplyGlass.
static const CGFloat FBPLGCornerAuto = -1.0; // use the target's own radius
static const CGFloat FBPLGCornerPill = -2.0; // half the target's height

static const void *kFBPLGSavedFill = &kFBPLGSavedFill;
static const void *kFBPLGSavedBorder = &kFBPLGSavedBorder;
static const void *kFBPLGSavedLayerFill = &kFBPLGSavedLayerFill;
// A top-bar button's own fill, saved before the shared capsule clears it.
static const void *kFBPLGButtonSavedFill = &kFBPLGButtonSavedFill;
static const void *kFBPLGButtonSavedLayerFill = &kFBPLGButtonSavedLayerFill;
static const void *kFBPLGButtonFillSaved = &kFBPLGButtonFillSaved;
// A non-glass effect view neutralised by FBPLGClearSolidFills: the effect
// it had before it was set to nil, restored when the toggle goes off.
static const void *kFBPLGSavedEffect = &kFBPLGSavedEffect;
// The union rect (in bar coordinates) a capsule container belongs to, so
// a second cluster on the same bar does not steal the first one's capsule.
static const void *kFBPLGCapsuleFrame = &kFBPLGCapsuleFrame;
// The last capsule frame logged for a bar, so the log is not spammed on
// every layout pass when nothing moved.
static const void *kFBPLGCapsuleLoggedFrame = &kFBPLGCapsuleLoggedFrame;

// One line per surface the first time it is glassed, so the exported log
// proves which surfaces the build actually found on the device.
#define FBPLGLogAppliedOnce(name)                                              \
    do {                                                                       \
        static BOOL _fbp_lg_logged = NO;                                       \
        if (!_fbp_lg_logged) {                                                 \
            _fbp_lg_logged = YES;                                              \
            FBPTraceLine(@"liquid glass: %@ applied", (name));                 \
        }                                                                      \
    } while (0)

#pragma mark - Glass pane

// A view that may carry a solid fill: anything plain. Labels, images and
// text views are content, never the fill, and must not be cleared; a plain
// container (including a ComponentKit container view) with an opaque fill
// is chrome and is cleared. The class-name check covers ComponentKit
// content views (CKTextComponentView, CKImageComponentView, ...), whose
// class is not UILabel/UIImageView.
static BOOL FBPLGIsPlainView(UIView *view) {
    if ([view isKindOfClass:UILabel.class] || [view isKindOfClass:UIImageView.class] ||
        [view isKindOfClass:UITextView.class] || [view isKindOfClass:UITextField.class]) return NO;
    NSString *name = NSStringFromClass(view.class);
    if ([name containsString:@"Label"] || [name containsString:@"Image"] ||
        [name containsString:@"Text"]) return NO;
    return YES;
}

// Short "r,g,b,a" description of a colour for the diagnostic log, or nil/?.
static NSString *FBPLGColorDesc(UIColor *color) {
    if (!color) return @"nil";
    CGFloat r = 0, g = 0, b = 0, a = 0;
    if ([color getRed:&r green:&g blue:&b alpha:&a]) {
        return [NSString stringWithFormat:@"%.2f,%.2f,%.2f,%.2f", r, g, b, a];
    }
    CGFloat white = 0;
    if ([color getWhite:&white alpha:&a]) {
        return [NSString stringWithFormat:@"w%.2f,%.2f", white, a];
    }
    return @"?";
}

// The view that actually carries the host's solid fill: the host itself, or
// the largest plain child that paints an opaque fill over at least half the
// host. Build #36 only accepted an exact UIView covering 90% of the host,
// so fills painted through a subclass view, an inset fill view, or a layer
// fill were missed entirely - and a missed fill is exactly the grey slab
// the user still saw. A layer background counts as a fill too.
static UIView *FBPLGGlassTarget(UIView *host) {
    CGFloat hostArea = CGRectGetWidth(host.bounds) * CGRectGetHeight(host.bounds);
    if (hostArea <= 0) return host;
    UIView *best = nil;
    CGFloat bestArea = 0;
    for (UIView *child in host.subviews) {
        if (!FBPLGIsPlainView(child)) continue;
        if (child.hidden || child.alpha < 0.99) continue;
        BOOL hasFill = NO;
        UIColor *fill = child.backgroundColor;
        if (fill && CGColorGetAlpha(fill.CGColor) >= 0.99) hasFill = YES;
        if (child.layer.backgroundColor &&
            CGColorGetAlpha(child.layer.backgroundColor) >= 0.99) hasFill = YES;
        if (!hasFill) continue;
        CGRect overlap = CGRectIntersection(child.frame, host.bounds);
        CGFloat area = CGRectGetWidth(overlap) * CGRectGetHeight(overlap);
        if (area >= 0.5 * hostArea && area > bestArea) {
            best = child;
            bestArea = area;
        }
    }
    return best ?: host;
}

// Crystal-clear glass: the default UIGlassEffect carries a light tint that
// reads as a flat grey slab over the app's black chrome. A clear tint keeps
// the refraction and drops the haze, like the iOS 27 clear icons. Every
// selector here is probed at runtime, so an SDK without it simply keeps the
// default effect.
static UIVisualEffect *FBPLGMakeGlassEffect(Class glassClass) {
    SEL tinted = NSSelectorFromString(@"glassEffectWithTintColor:");
    if ([glassClass respondsToSelector:tinted]) {
        UIVisualEffect *effect =
            ((id (*)(id, SEL, id))objc_msgSend)(glassClass, tinted, UIColor.clearColor);
        if ([effect isKindOfClass:UIVisualEffect.class]) {
            FBPLogOnce(@"liquid glass: effect tint=clear (class method)");
            return effect;
        }
    }
    UIVisualEffect *effect = [[glassClass alloc] init];
    if ([effect isKindOfClass:UIVisualEffect.class]) {
        SEL setTint = NSSelectorFromString(@"setTintColor:");
        if ([effect respondsToSelector:setTint]) {
            ((void (*)(id, SEL, id))objc_msgSend)(effect, setTint, UIColor.clearColor);
            // Read the tint back: on the user's iOS 27 the class method
            // does not exist, so this property is the only clear-tint
            // path. If the read-back is not clear, the grey the user sees
            // is the tint, not a fill - the log will say so.
            NSString *readback = @"?";
            @try {
                id tint = [effect valueForKey:@"tintColor"];
                readback = tint ? [NSString stringWithFormat:@"%@", tint] : @"nil";
            } @catch (NSException *ignored) {
                readback = @"unreadable";
            }
            FBPLogOnce(@"liquid glass: effect tint=clear (property) readback=%@", readback);
        } else {
            FBPLogOnce(@"liquid glass: effect tint=default");
        }
        return effect;
    }
    return nil;
}

// Clears every opaque solid fill under @c view (plain views and plain
// layers) and dematerialises any non-glass blur view, so a glass pane
// shows the real content behind it instead of Facebook's own grey fill.
// Content views (labels, images, text) are never touched, and neither are
// our own glass panes. Only used for chrome surfaces (onTop == NO); photo
// surfaces keep their fills. Every fill cleared here is saved on the view
// or layer itself and restored by FBPLGRestoreSolidFills.
static void FBPLGClearSolidFills(UIView *view) {
    if (!view) return;
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:view];
    NSMutableArray<NSNumber *> *depths = [NSMutableArray arrayWithObject:@0];
    NSInteger visited = 0;
    while (queue.count && visited < 64) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSNumber *depth = depths.firstObject;
        [depths removeObjectAtIndex:0];
        visited += 1;
        if ([candidate isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffectView *effectView = (UIVisualEffectView *)candidate;
            if (effectView.effect && glassClass &&
                ![effectView.effect isKindOfClass:glassClass] &&
                !objc_getAssociatedObject(effectView, kFBPLGSavedEffect)) {
                objc_setAssociatedObject(effectView, kFBPLGSavedEffect,
                                         effectView.effect,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                effectView.effect = nil;
                FBPTraceLine(@"liquid glass: neutralised blur on %@",
                             NSStringFromClass(candidate.class));
            }
            continue;
        }
        if (candidate != view && FBPLGIsPlainView(candidate) &&
            !candidate.hidden && candidate.alpha >= 0.99) {
            UIColor *fill = candidate.backgroundColor;
            if (fill && CGColorGetAlpha(fill.CGColor) >= 0.99 &&
                !objc_getAssociatedObject(candidate, kFBPLGSavedFill)) {
                objc_setAssociatedObject(candidate, kFBPLGSavedFill, fill,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                candidate.backgroundColor = UIColor.clearColor;
            }
            if (candidate.layer.backgroundColor &&
                CGColorGetAlpha(candidate.layer.backgroundColor) >= 0.99 &&
                !objc_getAssociatedObject(candidate, kFBPLGSavedLayerFill)) {
                UIColor *layerFill = [UIColor colorWithCGColor:candidate.layer.backgroundColor];
                if (layerFill) {
                    objc_setAssociatedObject(candidate, kFBPLGSavedLayerFill, layerFill,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    candidate.layer.backgroundColor = NULL;
                }
            }
        }
        // Plain layers painted under the view (e.g. a rounded fill layer):
        // saved on the layer itself, restored by FBPLGRestoreSolidFills.
        for (CALayer *layer in candidate.layer.sublayers) {
            if (layer.class == CALayer.class && layer.backgroundColor &&
                CGColorGetAlpha(layer.backgroundColor) >= 0.99 &&
                !objc_getAssociatedObject(layer, kFBPLGSavedLayerFill)) {
                UIColor *layerFill = [UIColor colorWithCGColor:layer.backgroundColor];
                if (layerFill) {
                    objc_setAssociatedObject(layer, kFBPLGSavedLayerFill, layerFill,
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    layer.backgroundColor = NULL;
                }
            }
        }
        if (depth.integerValue < 2) {
            for (UIView *child in candidate.subviews) {
                [queue addObject:child];
                [depths addObject:@(depth.integerValue + 1)];
            }
        }
    }
}

// Restores every fill and effect cleared by FBPLGClearSolidFills under
// @c view. The root view's own view fills are owned by FBPApplyGlass and
// are not touched here; its saved layer fills are restored.
static void FBPLGRestoreSolidFills(UIView *view) {
    if (!view) return;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:view];
    NSMutableArray<NSNumber *> *depths = [NSMutableArray arrayWithObject:@0];
    NSInteger visited = 0;
    while (queue.count && visited < 64) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        NSNumber *depth = depths.firstObject;
        [depths removeObjectAtIndex:0];
        visited += 1;
        if ([candidate isKindOfClass:UIVisualEffectView.class]) {
            UIVisualEffectView *effectView = (UIVisualEffectView *)candidate;
            id saved = objc_getAssociatedObject(effectView, kFBPLGSavedEffect);
            if (saved) {
                effectView.effect = (UIVisualEffect *)saved;
                objc_setAssociatedObject(effectView, kFBPLGSavedEffect, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            continue;
        }
        if (candidate != view) {
            id fill = objc_getAssociatedObject(candidate, kFBPLGSavedFill);
            if (fill) {
                candidate.backgroundColor = (fill == NSNull.null) ? nil : (UIColor *)fill;
                objc_setAssociatedObject(candidate, kFBPLGSavedFill, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
            id layerFill = objc_getAssociatedObject(candidate, kFBPLGSavedLayerFill);
            if (layerFill) {
                candidate.layer.backgroundColor = (layerFill == NSNull.null)
                    ? NULL : ((UIColor *)layerFill).CGColor;
                objc_setAssociatedObject(candidate, kFBPLGSavedLayerFill, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        for (CALayer *layer in candidate.layer.sublayers) {
            id layerFill = objc_getAssociatedObject(layer, kFBPLGSavedLayerFill);
            if (layerFill) {
                layer.backgroundColor = (layerFill == NSNull.null)
                    ? NULL : ((UIColor *)layerFill).CGColor;
                objc_setAssociatedObject(layer, kFBPLGSavedLayerFill, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        if (depth.integerValue < 2) {
            for (UIView *child in candidate.subviews) {
                [queue addObject:child];
                [depths addObject:@(depth.integerValue + 1)];
            }
        }
    }
}

// Removes one glass pane from @c host (if any) and restores the fills and
// effects saved when it was applied. Safe to call when no pane is present.
static void FBPRemoveGlass(UIView *host, NSInteger tag) {
    if (!host) return;
    UIView *target = FBPLGGlassTarget(host);
    UIVisualEffectView *glass = (UIVisualEffectView *)[target viewWithTag:tag];
    BOOL hadPane = (glass != nil);
    if (glass) [glass removeFromSuperview];
    id fill = objc_getAssociatedObject(target, kFBPLGSavedFill);
    if (fill) {
        NSNumber *border = objc_getAssociatedObject(target, kFBPLGSavedBorder);
        target.backgroundColor = (fill == NSNull.null) ? nil : (UIColor *)fill;
        if (border) target.layer.borderWidth = border.doubleValue;
        id layerFill = objc_getAssociatedObject(target, kFBPLGSavedLayerFill);
        target.layer.backgroundColor = (layerFill == NSNull.null || !layerFill)
            ? NULL : ((UIColor *)layerFill).CGColor;
        objc_setAssociatedObject(target, kFBPLGSavedLayerFill, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, kFBPLGSavedFill, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, kFBPLGSavedBorder, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    id hostFill = nil;
    id hostLayerFill = nil;
    if (target != host) {
        hostFill = objc_getAssociatedObject(host, kFBPLGSavedFill);
        if (hostFill) {
            host.backgroundColor = (hostFill == NSNull.null) ? nil : (UIColor *)hostFill;
            objc_setAssociatedObject(host, kFBPLGSavedFill, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        hostLayerFill = objc_getAssociatedObject(host, kFBPLGSavedLayerFill);
        if (hostLayerFill) {
            host.layer.backgroundColor = (hostLayerFill == NSNull.null)
                ? NULL : ((UIColor *)hostLayerFill).CGColor;
            objc_setAssociatedObject(host, kFBPLGSavedLayerFill, nil,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
    }
    if (hadPane || fill || hostFill || hostLayerFill) {
        FBPLGRestoreSolidFills(target);
        if (target != host) FBPLGRestoreSolidFills(host);
    }
}

// Applies (or, when the toggle is off, removes) one glass pane on @c host.
// @c cornerRadius is a literal radius, FBPLGCornerAuto for the target's own
// radius, or FBPLGCornerPill for a pill. When @c onTop is YES the pane is
// the topmost subview (photo surfaces); otherwise it sits behind the
// content. Returns YES when a pane is on screen afterwards.
static BOOL FBPApplyGlass(UIView *host, NSInteger tag, CGFloat cornerRadius, BOOL onTop) {
    if (!host) return NO;
    UIView *target = FBPLGGlassTarget(host);
    UIVisualEffectView *glass = (UIVisualEffectView *)[target viewWithTag:tag];

    if (!FBPEnabled(FBPKeyLiquidGlass)) {
        FBPRemoveGlass(host, tag);
        return NO;
    }

    // iOS 26 and later only: below it there is no glass to ask for, and an
    // imitation would read worse than the chrome Facebook already draws.
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (!glassClass) return NO;

    if (!glass) {
        UIColor *fillBefore = target.backgroundColor;
        CGColorRef layerFillBefore = target.layer.backgroundColor;
        UIVisualEffect *effect = FBPLGMakeGlassEffect(glassClass);
        if (!effect) return NO;
        objc_setAssociatedObject(target, kFBPLGSavedFill,
                                 target.backgroundColor ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, kFBPLGSavedBorder,
                                 @(target.layer.borderWidth),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIColor *layerFill = target.layer.backgroundColor
            ? [UIColor colorWithCGColor:target.layer.backgroundColor] : nil;
        objc_setAssociatedObject(target, kFBPLGSavedLayerFill,
                                 layerFill ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (target != host) {
            objc_setAssociatedObject(host, kFBPLGSavedFill,
                                     host.backgroundColor ?: (id)NSNull.null,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            UIColor *hostLayerFill = host.layer.backgroundColor
                ? [UIColor colorWithCGColor:host.layer.backgroundColor] : nil;
            objc_setAssociatedObject(host, kFBPLGSavedLayerFill,
                                     hostLayerFill ?: (id)NSNull.null,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            host.backgroundColor = UIColor.clearColor;
            host.layer.backgroundColor = NULL;
        }
        glass = [[UIVisualEffectView alloc] initWithEffect:effect];
        glass.tag = tag;
        glass.userInteractionEnabled = NO;
        glass.autoresizingMask =
            UIViewAutoresizingFlexibleWidth | UIViewAutoresizingFlexibleHeight;
        // Delicate edge light only: no tint, no haze, no extra fill. The
        // effect itself does the refraction; the hairline just keeps the
        // edge readable on dark backgrounds.
        glass.layer.borderColor = [[UIColor whiteColor] colorWithAlphaComponent:0.18].CGColor;
        glass.layer.borderWidth = 0.5;
        if (onTop) {
            [target addSubview:glass];
        } else {
            [target insertSubview:glass atIndex:0];
        }
        // One diagnostic line per pane: the fill the pane was placed over.
        // If the next log still shows grey, this line proves whether a
        // fill was left behind and which view carries it.
        FBPTraceLine(@"liquid glass: pane %lx host=%@ %@ target=%@ fill=%@ layerFill=%@",
                     (long)tag, NSStringFromClass(host.class),
                     NSStringFromCGRect(host.bounds),
                     NSStringFromClass(target.class),
                     FBPLGColorDesc(fillBefore),
                     layerFillBefore ? FBPLGColorDesc([UIColor colorWithCGColor:layerFillBefore]) : @"nil");
    }
    glass.frame = target.bounds;
    CGFloat radius = cornerRadius;
    if (radius == FBPLGCornerAuto) radius = target.layer.cornerRadius;
    if (radius == FBPLGCornerPill) radius = CGRectGetHeight(target.bounds) / 2.0;
    glass.layer.cornerRadius = radius;
    glass.layer.masksToBounds = YES;
    target.backgroundColor = UIColor.clearColor;
    target.layer.backgroundColor = NULL;
    target.layer.borderWidth = 0.0;
    // Facebook re-applies its chrome fills on layout, so the host's fills
    // are re-cleared on every pass, not only when the pane is created.
    // Build #36 only re-cleared the target, which is how a grey fill came
    // back on the host after the first layout.
    if (target != host) {
        host.backgroundColor = UIColor.clearColor;
        host.layer.backgroundColor = NULL;
    }
    if (!onTop) FBPLGClearSolidFills(target);
    if (onTop) [target bringSubviewToFront:glass];
    return YES;
}

#pragma mark - View search

// Best-effort readable text for a view: accessibility label, then a label's
// text, then any -text / -attributedString the view answers to. Only used to
// recognise the composer and the comment input, never logged.
static NSString *FBPLGViewText(UIView *view) {
    NSString *label = view.accessibilityLabel;
    if (label.length) return label;
    if ([view isKindOfClass:UILabel.class]) return ((UILabel *)view).text;
    id candidate = (id)view;
    if ([candidate respondsToSelector:@selector(text)]) {
        id text = [candidate text];
        if ([text isKindOfClass:NSString.class]) return (NSString *)text;
    }
    if ([candidate respondsToSelector:@selector(attributedString)]) {
        NSAttributedString *styled = [candidate attributedString];
        if (styled.string.length) return styled.string;
    }
    return nil;
}

// Breadth-first search under @c root for the first view the block accepts,
// bounded so a layout pass never walks an unbounded tree.
static UIView *FBPLGFirstViewWhere(UIView *root, NSInteger limit,
                                   BOOL (^test)(UIView *candidate)) {
    if (!root) return nil;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (queue.count && visited < limit) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        if (test(candidate)) return candidate;
        [queue addObjectsFromArray:candidate.subviews];
    }
    return nil;
}

// Same walk, collecting every match up to @c maxCount.
static NSArray<UIView *> *FBPLGCollectViewsWhere(UIView *root, NSInteger limit,
                                                 NSInteger maxCount,
                                                 BOOL (^test)(UIView *candidate)) {
    NSMutableArray<UIView *> *found = [NSMutableArray array];
    if (!root) return found;
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (queue.count && visited < limit && (NSInteger)found.count < maxCount) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        if (test(candidate)) [found addObject:candidate];
        [queue addObjectsFromArray:candidate.subviews];
    }
    return found;
}

// Nearest ancestor (self included) whose frame passes @c test, at most @c depth
// levels up.
static UIView *FBPLGAncestorWhere(UIView *view, NSInteger depth,
                                  BOOL (^test)(UIView *candidate)) {
    UIView *current = view;
    while (current && depth-- > 0) {
        if (test(current)) return current;
        current = current.superview;
    }
    return nil;
}

static CGRect FBPLGRectInWindow(UIView *view) {
    return [view convertRect:view.bounds toView:nil];
}

#pragma mark - Top bar

// A top-bar button's own solid fill, saved before the shared capsule
// clears it so the icons float on the capsule instead of sitting in dark
// circles. Restored when the toggle goes off. The button-specific keys keep
// this apart from the fills FBPApplyGlass saves for its own panes.
static void FBPLGClearButtonFill(UIView *button) {
    if (objc_getAssociatedObject(button, kFBPLGButtonFillSaved)) return;
    objc_setAssociatedObject(button, kFBPLGButtonSavedFill,
                             button.backgroundColor ?: (id)NSNull.null,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIColor *layerFill = button.layer.backgroundColor
        ? [UIColor colorWithCGColor:button.layer.backgroundColor] : nil;
    objc_setAssociatedObject(button, kFBPLGButtonSavedLayerFill,
                             layerFill ?: (id)NSNull.null,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    UIView *target = FBPLGGlassTarget(button);
    if (target != button) {
        objc_setAssociatedObject(target, kFBPLGButtonSavedFill,
                                 target.backgroundColor ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        UIColor *targetLayerFill = target.layer.backgroundColor
            ? [UIColor colorWithCGColor:target.layer.backgroundColor] : nil;
        objc_setAssociatedObject(target, kFBPLGButtonSavedLayerFill,
                                 targetLayerFill ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        target.backgroundColor = UIColor.clearColor;
        target.layer.backgroundColor = NULL;
    }
    objc_setAssociatedObject(button, kFBPLGButtonFillSaved, @YES,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    button.backgroundColor = UIColor.clearColor;
    button.layer.backgroundColor = NULL;
}

static void FBPLGRestoreButtonFill(UIView *button) {
    if (!objc_getAssociatedObject(button, kFBPLGButtonFillSaved)) return;
    id fill = objc_getAssociatedObject(button, kFBPLGButtonSavedFill);
    id layerFill = objc_getAssociatedObject(button, kFBPLGButtonSavedLayerFill);
    button.backgroundColor = (fill == NSNull.null) ? nil : (UIColor *)fill;
    button.layer.backgroundColor = (layerFill == NSNull.null || !layerFill)
        ? NULL : ((UIColor *)layerFill).CGColor;
    UIView *target = FBPLGGlassTarget(button);
    if (target != button) {
        id targetFill = objc_getAssociatedObject(target, kFBPLGButtonSavedFill);
        id targetLayerFill = objc_getAssociatedObject(target, kFBPLGButtonSavedLayerFill);
        if (targetFill) {
            target.backgroundColor = (targetFill == NSNull.null) ? nil : (UIColor *)targetFill;
        }
        if (targetLayerFill) {
            target.layer.backgroundColor = (targetLayerFill == NSNull.null)
                ? NULL : ((UIColor *)targetLayerFill).CGColor;
        }
        objc_setAssociatedObject(target, kFBPLGButtonSavedFill, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, kFBPLGButtonSavedLayerFill, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    objc_setAssociatedObject(button, kFBPLGButtonSavedFill, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kFBPLGButtonSavedLayerFill, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    objc_setAssociatedObject(button, kFBPLGButtonFillSaved, nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

// Lowest ancestor containing every view in @c views (a view counts as
// containing itself).
static UIView *FBPLGLowestCommonAncestor(NSArray<UIView *> *views) {
    if (!views.count) return nil;
    UIView *ancestor = views.firstObject;
    while (ancestor) {
        BOOL containsAll = YES;
        for (UIView *view in views) {
            if (view != ancestor && ![view isDescendantOfView:ancestor]) {
                containsAll = NO;
                break;
            }
        }
        if (containsAll) return ancestor;
        ancestor = ancestor.superview;
    }
    return nil;
}

// Round icon buttons (+, search, Messenger): square-ish views 28-52pt. The
// wordmark is wide, so the aspect test keeps it out. Buttons standing close
// together share one floating capsule - a single pill holding the icons side
// by side, in the style the user approved - carried by a plain container
// view in the bar sized to the union of the buttons' frames, so the
// capsule works even when the buttons share no tight container (on the
// feed bar they do not). Each button's own dark fill is cleared so the
// icons float on the capsule. A lone button keeps its own round pane.
// Descending into a glassed button is skipped, so a button and its inner
// icon are not both glassed.
static void FBPLGApplyTopBarButtons(UIView *bar) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:bar];
    NSMutableArray<UIView *> *buttons = [NSMutableArray array];
    NSInteger visited = 0;
    while (queue.count && visited < 300) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        if (candidate != bar) {
            CGFloat w = CGRectGetWidth(candidate.bounds);
            CGFloat h = CGRectGetHeight(candidate.bounds);
            if (w >= 28 && w <= 52 && h >= 28 && h <= 52 && w / h > 0.8 && w / h < 1.25) {
                [buttons addObject:candidate];
                continue;
            }
        }
        [queue addObjectsFromArray:candidate.subviews];
    }
    if (!buttons.count) return;

    // Cluster buttons standing next to each other (a gap of at most 24pt in
    // window space, so different superviews still compare); the hamburger
    // on the left and the + / search / Messenger cluster on the right land
    // in different clusters.
    NSArray<UIView *> *sorted = [buttons sortedArrayUsingComparator:^NSComparisonResult(UIView *a, UIView *b) {
        CGFloat ax = CGRectGetMinX(FBPLGRectInWindow(a));
        CGFloat bx = CGRectGetMinX(FBPLGRectInWindow(b));
        if (ax < bx) return NSOrderedAscending;
        if (ax > bx) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    NSMutableArray<NSArray<UIView *> *> *clusters = [NSMutableArray array];
    NSMutableArray<UIView *> *current = [NSMutableArray array];
    CGFloat clusterMaxX = 0;
    for (UIView *button in sorted) {
        CGRect inWindow = FBPLGRectInWindow(button);
        if (current.count && CGRectGetMinX(inWindow) - clusterMaxX > 24) {
            [clusters addObject:[current copy]];
            [current removeAllObjects];
        }
        [current addObject:button];
        clusterMaxX = MAX(clusterMaxX, CGRectGetMaxX(inWindow));
    }
    if (current.count) [clusters addObject:[current copy]];

    for (NSArray<UIView *> *cluster in clusters) {
        if (!FBPEnabled(FBPKeyLiquidGlass)) {
            for (UIView *button in cluster) {
                FBPLGRestoreButtonFill(button);
                FBPApplyGlass(button, kFBPLGTagTopBarButton, FBPLGCornerPill, NO);
            }
            UIView *container = (UIView *)[bar viewWithTag:kFBPLGTagTopBarClusterContainer];
            if (container) {
                FBPApplyGlass(container, kFBPLGTagTopBarCluster, FBPLGCornerPill, NO);
                [container removeFromSuperview];
            }
            // Drop any capsule pane an earlier build put on the buttons' container.
            UIView *lca = FBPLGLowestCommonAncestor(cluster);
            if (lca) FBPApplyGlass(lca, kFBPLGTagTopBarCluster, FBPLGCornerPill, NO);
            continue;
        }
        if (cluster.count >= 2) {
            // One floating capsule holding the whole cluster, sized to the
            // union of the buttons' frames in the bar. Build #36 glassed
            // the buttons' lowest common ancestor and only when it was
            // tight; on the feed bar the ancestor is the bar itself, so
            // the test failed and the buttons stayed separate grey
            // circles. A plain container in the bar carries the pane
            // instead, so the capsule works on every bar.
            CGRect unionRect = CGRectNull;
            for (UIView *button in cluster) {
                unionRect = CGRectUnion(unionRect, [button convertRect:button.bounds toView:bar]);
            }
            if (!CGRectIsNull(unionRect) && CGRectGetWidth(unionRect) > 0) {
                CGRect capsuleFrame = CGRectInset(unionRect, -6, -4);
                UIView *container = (UIView *)[bar viewWithTag:kFBPLGTagTopBarClusterContainer];
                BOOL ownsCapsule = NO;
                if (container) {
                    NSValue *owned = objc_getAssociatedObject(container, kFBPLGCapsuleFrame);
                    ownsCapsule = owned && CGRectEqualToRect([owned CGRectValue], unionRect);
                }
                if (!container) {
                    UIView *slot = cluster.firstObject;
                    while (slot.superview && slot.superview != bar) slot = slot.superview;
                    container = [[UIView alloc] initWithFrame:capsuleFrame];
                    container.tag = kFBPLGTagTopBarClusterContainer;
                    container.userInteractionEnabled = NO;
                    container.backgroundColor = UIColor.clearColor;
                    if (slot.superview == bar) {
                        [bar insertSubview:container belowSubview:slot];
                    } else {
                        [bar insertSubview:container atIndex:0];
                    }
                    objc_setAssociatedObject(container, kFBPLGCapsuleFrame,
                                             [NSValue valueWithCGRect:unionRect],
                                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                    ownsCapsule = YES;
                }
                if (ownsCapsule) {
                    container.frame = capsuleFrame;
                    // Migrate: drop any capsule pane build #36 put on the LCA.
                    UIView *lca = FBPLGLowestCommonAncestor(cluster);
                    if (lca && lca != bar) FBPRemoveGlass(lca, kFBPLGTagTopBarCluster);
                    if (FBPApplyGlass(container, kFBPLGTagTopBarCluster, FBPLGCornerPill, NO)) {
                        for (UIView *button in cluster) {
                            FBPLGClearButtonFill(button);
                            // A round pane placed on this button by an
                            // earlier pass would sit inside the capsule
                            // and read grey.
                            UIView *solo = (UIView *)[button viewWithTag:kFBPLGTagTopBarButton];
                            if (solo) [solo removeFromSuperview];
                        }
                        NSValue *last = objc_getAssociatedObject(bar, kFBPLGCapsuleLoggedFrame);
                        if (!last || !CGRectEqualToRect([last CGRectValue], capsuleFrame)) {
                            objc_setAssociatedObject(bar, kFBPLGCapsuleLoggedFrame,
                                                     [NSValue valueWithCGRect:capsuleFrame],
                                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
                            FBPTraceLine(@"liquid glass: top bar cluster applied buttons=%lu frame=%@",
                                         (unsigned long)cluster.count,
                                         NSStringFromCGRect(capsuleFrame));
                        }
                    }
                    continue;
                }
                // A second cluster sharing the bar: fall through to one
                // round pane per button instead of stealing the capsule.
            }
        }
        for (UIView *button in cluster) {
            if (FBPApplyGlass(button, kFBPLGTagTopBarButton, FBPLGCornerPill, NO)) {
                FBPLGLogAppliedOnce(@"top bar button");
            }
        }
    }
}

static void FBPLGApplyTopBar(UIView *bar) {
    if (!bar) return;
    // No glass on the bar background itself: the user asked to drop the
    // liquid header. Only the buttons get glass. Any pane an earlier
    // build left on the bar is removed here.
    FBPRemoveGlass(bar, kFBPLGTagTopBar);
    FBPLGApplyTopBarButtons(bar);
}

#pragma mark - Feed scan (composer, stories, action bar, post card)

// One throttled pass over the feed window. The composer, the story cards and
// the action bars all live here; each is found independently, so a miss on
// one costs only that surface. Runs on the feed collection view's layout,
// throttled so scrolling does not pay for a full walk on every frame.
static CFAbsoluteTime gFBPLGFeedScannedAt = 0;

static void FBPLGScanFeed(UIWindow *window) {
    if (!window) return;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - gFBPLGFeedScannedAt < 1.5) return;
    gFBPLGFeedScannedAt = now;

    // Composer pill: the text view carrying the placeholder, then the pill
    // around it (34-64pt tall, wider than 200pt).
    UIView *composerText = FBPLGFirstViewWhere(window, 1500, ^BOOL(UIView *candidate) {
        NSString *text = FBPLGViewText(candidate);
        if (!text.length) return NO;
        return [text hasPrefix:@"Bạn đang nghĩ gì"] ||
               [text hasPrefix:@"What's on your mind"];
    });
    if (composerText) {
        UIView *pill = FBPLGAncestorWhere(composerText, 6, ^BOOL(UIView *candidate) {
            CGFloat w = CGRectGetWidth(candidate.bounds);
            CGFloat h = CGRectGetHeight(candidate.bounds);
            return h >= 34 && h <= 64 && w > 200;
        });
        if (pill && FBPApplyGlass(pill, kFBPLGTagComposer, FBPLGCornerPill, NO)) {
            FBPLGLogAppliedOnce(@"composer");
        }
    }

    // Story cards: a tray cell whose reuse identifier names stories, or a
    // rounded card of story size in the top band inside a horizontal
    // scroller. The photo fills the card, so the pane goes on top of it.
    NSArray<UIView *> *cards = FBPLGCollectViewsWhere(window, 1500, 8, ^BOOL(UIView *candidate) {
        // The tray cells on the installed Facebook build are not always
        // UICollectionViewCells, so the reuse identifier is probed instead
        // of required, and the geometric checks below carry the match.
        NSString *reuse = nil;
        if ([candidate respondsToSelector:@selector(reuseIdentifier)]) {
            reuse = [(id)candidate reuseIdentifier];
        }
        if (reuse.length) {
            NSString *lower = reuse.lowercaseString;
            if ([lower containsString:@"story"] || [lower containsString:@"snack"] ||
                [lower containsString:@"bucket"]) return YES;
        }
        CGFloat w = CGRectGetWidth(candidate.bounds);
        CGFloat h = CGRectGetHeight(candidate.bounds);
        if (w < 90 || w > 140 || h < 150 || h > 220) return NO;
        // ComponentKit cards often carry their rounding on a mask or a
        // child, not on the view's own layer, so a radius of 0 must not
        // reject an otherwise story-sized card in the tray. Build #36
        // required 10-20 and found no cards at all.
        if (candidate.layer.cornerRadius > 20) return NO;
        CGRect inWindow = FBPLGRectInWindow(candidate);
        if (CGRectGetMinY(inWindow) > 420) return NO;
        UIView *ancestor = candidate.superview;
        while (ancestor) {
            if ([ancestor isKindOfClass:UIScrollView.class]) {
                UIScrollView *scroll = (UIScrollView *)ancestor;
                if (scroll.contentSize.width > CGRectGetWidth(scroll.bounds) + 10) return YES;
            }
            ancestor = ancestor.superview;
        }
        return NO;
    });
    for (UIView *card in cards) {
        if (FBPApplyGlass(card, kFBPLGTagStoryCard, FBPLGCornerAuto, YES)) {
            FBPLGLogAppliedOnce(@"story card");
        }
    }
    static BOOL _fbp_lg_storyLogged = NO;
    if (!_fbp_lg_storyLogged && composerText) {
        _fbp_lg_storyLogged = YES;
        FBPTraceLine(@"liquid glass: story scan cards=%lu",
                     (unsigned long)cards.count);
    }

    // Post action bars: found by the like button's accessibility identifier,
    // which the tweak already declares. Each button-like child becomes its
    // own glass pill, like the approved mockup; if the row has no separable
    // buttons the whole bar is glassed instead. The enclosing post cell is
    // glassed as well, so the post reads as one glass card.
    NSArray<UIView *> *likeButtons = FBPLGCollectViewsWhere(window, 1500, 6, ^BOOL(UIView *candidate) {
        return [candidate.accessibilityIdentifier isEqualToString:FBPAXFeedLikeButton];
    });
    for (UIView *like in likeButtons) {
        UIView *bar = FBPLGAncestorWhere(like, 8, ^BOOL(UIView *candidate) {
            CGFloat w = CGRectGetWidth(candidate.bounds);
            CGFloat h = CGRectGetHeight(candidate.bounds);
            return h >= 36 && h <= 64 && w > 300;
        });
        if (!bar) continue;
        NSInteger glassedButtons = 0;
        for (UIView *child in bar.subviews) {
            CGFloat w = CGRectGetWidth(child.bounds);
            CGFloat h = CGRectGetHeight(child.bounds);
            if (h >= 28 && h <= 52 && w >= 50 && w <= 220) {
                if (FBPApplyGlass(child, kFBPLGTagActionButton, FBPLGCornerPill, NO)) {
                    glassedButtons += 1;
                }
            }
        }
        if (glassedButtons >= 2) {
            FBPLGLogAppliedOnce(@"action bar pills");
        } else if (FBPApplyGlass(bar, kFBPLGTagActionBar, FBPLGCornerAuto, NO)) {
            FBPLGLogAppliedOnce(@"action bar");
        }
        UIView *cell = FBPLGAncestorWhere(bar, 6, ^BOOL(UIView *candidate) {
            return [candidate isKindOfClass:UICollectionViewCell.class];
        });
        if (cell) {
            UIView *content = [(id)cell contentView];
            if (content && FBPApplyGlass(content, kFBPLGTagPostCard, FBPLGCornerAuto, YES)) {
                FBPLGLogAppliedOnce(@"post card");
            }
        }
    }
}

#pragma mark - Comment sheet

// Driven by a comment bubble header's layout: a bubble header only exists
// while the comment UI is on screen. From it, the sheet panel is the wide
// tall ancestor that holds the comment input; each bubble is the rounded
// ancestor of its header; the input bar is the pill around the "Viết bình
// luận..." text.
static void FBPLGApplyCommentSheet(UIView *header) {
    if (!header || !header.window) return;
    UIView *panel = FBPLGAncestorWhere(header, 10, ^BOOL(UIView *candidate) {
        CGFloat w = CGRectGetWidth(candidate.bounds);
        CGFloat h = CGRectGetHeight(candidate.bounds);
        if (w < 360 || h < 400) return NO;
        CGRect inWindow = FBPLGRectInWindow(candidate);
        if (CGRectGetMinY(inWindow) < 80) return NO;
        return YES;
    });
    if (panel) {
        UIView *input = FBPLGFirstViewWhere(panel, 400, ^BOOL(UIView *candidate) {
            NSString *text = FBPLGViewText(candidate);
            if (!text.length) return NO;
            return [text hasPrefix:@"Viết bình luận"] ||
                   [text hasPrefix:@"Write a comment"];
        });
        if (input) {
            CGFloat radius = panel.layer.cornerRadius > 0 ? panel.layer.cornerRadius : 20.0;
            if (FBPApplyGlass(panel, kFBPLGTagCommentSheet, radius, NO)) {
                FBPLGLogAppliedOnce(@"comment sheet");
            }
            UIView *pill = FBPLGAncestorWhere(input, 6, ^BOOL(UIView *candidate) {
                CGFloat w = CGRectGetWidth(candidate.bounds);
                CGFloat h = CGRectGetHeight(candidate.bounds);
                return h >= 34 && h <= 56 && w > 250;
            });
            if (pill && FBPApplyGlass(pill, kFBPLGTagCommentInput, FBPLGCornerPill, NO)) {
                FBPLGLogAppliedOnce(@"comment input");
            }
        }
    }
    UIView *bubble = FBPLGAncestorWhere(header, 4, ^BOOL(UIView *candidate) {
        if (candidate == header) return NO;
        CGFloat w = CGRectGetWidth(candidate.bounds);
        CGFloat h = CGRectGetHeight(candidate.bounds);
        return candidate.layer.cornerRadius >= 8 && h >= 40 && h <= 220 && w > 150;
    });
    if (bubble && FBPApplyGlass(bubble, kFBPLGTagCommentBubble, FBPLGCornerAuto, NO)) {
        FBPLGLogAppliedOnce(@"comment bubble");
    }
}

#pragma mark - Hooks

%group FBPGlassTopBar

%hook FBNavigationBar

- (void)layoutSubviews {
    FBPTraceFire("liquidglass.FBNavigationBar.layoutSubviews");
    %orig;
    FBPLGApplyTopBar((UIView *)self);
}

%end

%hook FBMovableNavigationBarView

- (void)layoutSubviews {
    FBPTraceFire("liquidglass.FBMovableNavigationBarView.layoutSubviews");
    %orig;
    FBPLGApplyTopBar((UIView *)self);
}

%end

%end // FBPGlassTopBar

%group FBPGlassFeed

%hook FBNewsFeedCollectionView

- (void)layoutSubviews {
    FBPTraceFire("liquidglass.FBNewsFeedCollectionView.layoutSubviews");
    %orig;
    FBPLGScanFeed(self.window);
}

%end

%end // FBPGlassFeed

%group FBPGlassComments

%hook FBCommentBubbleHeaderView

- (void)layoutSubviews {
    FBPTraceFire("liquidglass.FBCommentBubbleHeaderView.layoutSubviews");
    %orig;
    FBPLGApplyCommentSheet((UIView *)self);
}

%end

%end // FBPGlassComments

#pragma mark - Init

void FBPInitLiquidGlassHooks(void) {
    if (objc_getClass("FBNavigationBar") || objc_getClass("FBMovableNavigationBarView")) {
        FBP_ONCE(gGlassTopBar) { %init(FBPGlassTopBar); }
    }

    if (objc_getClass("FBNewsFeedCollectionView")) {
        FBP_ONCE(gGlassFeed) { %init(FBPGlassFeed); }
    }

    if (objc_getClass("FBCommentBubbleHeaderView")) {
        FBP_ONCE(gGlassComments) { %init(FBPGlassComments); }
    }

    FBPLogOnce(@"liquid glass: top bar + feed + comments installed (off by default)");
}
