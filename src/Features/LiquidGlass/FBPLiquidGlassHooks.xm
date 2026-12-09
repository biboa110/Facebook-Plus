// Liquid Glass: crystal-clear native glass over Facebook's main chrome.
//
// The look is iOS 27 Liquid Glass exactly as the user approved it: fully
// see-through, no tint and no haze, only a delicate refraction at the edges.
// Every surface below is one plain UIGlassEffect with the host's own solid
// fill cleared, so what shows through the glass is the real content behind
// it. The bottom tab bar already has its own glass (FBPChromeHooks) and is
// not touched here.
//
// Surfaces, each independent so one missing view costs only that surface:
//   - top bar (FBNavigationBar / FBMovableNavigationBarView) and its round
//     icon buttons (+, search, Messenger)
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
static const NSInteger kFBPLGTagComposer = 0x46424C03;
static const NSInteger kFBPLGTagStoryCard = 0x46424C04;
static const NSInteger kFBPLGTagActionBar = 0x46424C05;
static const NSInteger kFBPLGTagActionButton = 0x46424C06;
static const NSInteger kFBPLGTagPostCard = 0x46424C07;
static const NSInteger kFBPLGTagCommentSheet = 0x46424C08;
static const NSInteger kFBPLGTagCommentBubble = 0x46424C09;
static const NSInteger kFBPLGTagCommentInput = 0x46424C0A;

// Corner-radius sentinels for FBPApplyGlass.
static const CGFloat FBPLGCornerAuto = -1.0; // use the target's own radius
static const CGFloat FBPLGCornerPill = -2.0; // half the target's height

static const void *kFBPLGSavedFill = &kFBPLGSavedFill;
static const void *kFBPLGSavedBorder = &kFBPLGSavedBorder;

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

// The view that actually carries the host's solid fill: the host itself, or
// a plain full-bleed UIView child when the host paints its fill through one.
// Only an exact UIView counts: ComponentKit text and image views are content,
// never the fill, and must not be cleared.
static UIView *FBPLGGlassTarget(UIView *host) {
    CGFloat hostArea = CGRectGetWidth(host.bounds) * CGRectGetHeight(host.bounds);
    if (hostArea <= 0) return host;
    for (UIView *child in host.subviews) {
        if (child.class != UIView.class) continue;
        if (child.hidden || child.alpha < 0.99) continue;
        UIColor *fill = child.backgroundColor;
        if (!fill || CGColorGetAlpha(fill.CGColor) < 0.99) continue;
        CGRect overlap = CGRectIntersection(child.frame, host.bounds);
        CGFloat area = CGRectGetWidth(overlap) * CGRectGetHeight(overlap);
        if (area >= 0.9 * hostArea) return child;
    }
    return host;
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
        if (!glass) return NO;
        [glass removeFromSuperview];
        id fill = objc_getAssociatedObject(target, kFBPLGSavedFill);
        NSNumber *border = objc_getAssociatedObject(target, kFBPLGSavedBorder);
        target.backgroundColor = (fill == NSNull.null) ? nil : (UIColor *)fill;
        target.layer.borderWidth = border.doubleValue;
        objc_setAssociatedObject(target, kFBPLGSavedFill, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, kFBPLGSavedBorder, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (target != host) {
            id hostFill = objc_getAssociatedObject(host, kFBPLGSavedFill);
            if (hostFill) {
                host.backgroundColor = (hostFill == NSNull.null) ? nil : (UIColor *)hostFill;
                objc_setAssociatedObject(host, kFBPLGSavedFill, nil,
                                         OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            }
        }
        return NO;
    }

    // iOS 26 and later only: below it there is no glass to ask for, and an
    // imitation would read worse than the chrome Facebook already draws.
    Class glassClass = NSClassFromString(@"UIGlassEffect");
    if (!glassClass) return NO;

    if (!glass) {
        UIVisualEffect *effect = [[glassClass alloc] init];
        if (![effect isKindOfClass:UIVisualEffect.class]) return NO;
        objc_setAssociatedObject(target, kFBPLGSavedFill,
                                 target.backgroundColor ?: (id)NSNull.null,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(target, kFBPLGSavedBorder,
                                 @(target.layer.borderWidth),
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (target != host) {
            objc_setAssociatedObject(host, kFBPLGSavedFill,
                                     host.backgroundColor ?: (id)NSNull.null,
                                     OBJC_ASSOCIATION_RETAIN_NONATOMIC);
            host.backgroundColor = UIColor.clearColor;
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
    }
    glass.frame = target.bounds;
    CGFloat radius = cornerRadius;
    if (radius == FBPLGCornerAuto) radius = target.layer.cornerRadius;
    if (radius == FBPLGCornerPill) radius = CGRectGetHeight(target.bounds) / 2.0;
    glass.layer.cornerRadius = radius;
    glass.layer.masksToBounds = YES;
    target.backgroundColor = UIColor.clearColor;
    target.layer.borderWidth = 0.0;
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

// Round icon buttons (+, search, Messenger): square-ish views 28-52pt. The
// wordmark is wide, so the aspect test keeps it out. Descending into a
// glassed button is skipped, so a button and its inner icon are not both
// glassed.
static void FBPLGApplyTopBarButtons(UIView *bar) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:bar];
    NSInteger visited = 0;
    while (queue.count && visited < 300) {
        UIView *candidate = queue.firstObject;
        [queue removeObjectAtIndex:0];
        visited += 1;
        if (candidate != bar) {
            CGFloat w = CGRectGetWidth(candidate.bounds);
            CGFloat h = CGRectGetHeight(candidate.bounds);
            if (w >= 28 && w <= 52 && h >= 28 && h <= 52 && w / h > 0.8 && w / h < 1.25) {
                if (FBPApplyGlass(candidate, kFBPLGTagTopBarButton, FBPLGCornerPill, NO)) {
                    FBPLGLogAppliedOnce(@"top bar button");
                }
                continue;
            }
        }
        [queue addObjectsFromArray:candidate.subviews];
    }
}

static void FBPLGApplyTopBar(UIView *bar) {
    if (!bar) return;
    if (FBPApplyGlass(bar, kFBPLGTagTopBar, FBPLGCornerAuto, NO)) {
        FBPLGLogAppliedOnce(@"top bar");
    }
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
        if (![candidate isKindOfClass:UICollectionViewCell.class]) return NO;
        NSString *reuse = [(id)candidate reuseIdentifier];
        if (reuse.length) {
            NSString *lower = reuse.lowercaseString;
            if ([lower containsString:@"story"] || [lower containsString:@"snack"] ||
                [lower containsString:@"bucket"]) return YES;
        }
        CGFloat w = CGRectGetWidth(candidate.bounds);
        CGFloat h = CGRectGetHeight(candidate.bounds);
        if (w < 90 || w > 140 || h < 150 || h > 220) return NO;
        if (candidate.layer.cornerRadius < 10 || candidate.layer.cornerRadius > 20) return NO;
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
