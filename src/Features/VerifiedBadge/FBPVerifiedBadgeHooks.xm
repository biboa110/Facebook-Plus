// Local-only cosmetic verified badge (NOT real Meta verification).
//
// When the toggle is on and the user has entered their exact Facebook
// display name in Settings > Appearance, this draws a blue check badge
// immediately after that name wherever it appears — i.e. on the user's own
// posts, comments and profile header. It is purely on-device: nothing is
// sent to Facebook, no account state changes, and nobody on another device
// sees it.
//
// Why the earlier approaches could not work (verified on-device 2026-12-08,
// builds #2–#4, commits 40ed2d2, 7837834, 4c0b119 — Settings side proven
// working, profile header still bare every time):
// Facebook's feed and profile are ComponentKit surfaces. A ComponentKit
// text component (CKTextComponent / Texture ASTextNode) draws its
// attributed string straight into the hosting view's layer with CoreText.
// There is NO UILabel holding the name, and — the point the #4 build
// missed — there may be NO dedicated UIView for the name at all: the name
// can exist only as a string inside a hosting view (its accessibilityLabel,
// or an attributed string on a container), with the glyphs painted into
// that host's layer. So:
//   * hooking UILabel -setText:/-setAttributedText: can never fire, and
//   * scanning for a view that exposes attributedText, or whose class name
//     contains Text/Label/Component/Node, and whose string EQUALS the name,
//     misses it too — the host's string is a longer summary ("Phung The
//     Anh, ...") or the host has no text accessor at all, and the profile
//     header is not a UICollectionViewCell, so the cell scan never ran
//     for it. Attaching the badge as a subview OF the text view also fails
//     when no such view exists.
//
// This version therefore works differently, in three layers:
//   1. The UILabel hooks are kept as a fast path for any real UILabel.
//   2. A window-level scan walks the key window's hierarchy for ANY view
//      (no class-name gate) whose displayed string — text, attributedText
//      or accessibilityLabel — CONTAINS the stored name as a standalone
//      name (word boundaries on both sides), and attaches the badge as a
//      subview of that view's SUPERVIEW, positioned at the right edge of
//      the name's text, vertically centred on the view's frame. That
//      works even when the name is only painted into a hosting layer,
//      because the hosting view's frame is where the text lives. When
//      several nested views match, only the deepest (smallest) one gets a
//      badge, so a cell and its inner text view do not double-badge.
//   3. The scan is driven by UICollectionViewCell -layoutSubviews and by
//      UIView -didMoveToWindow, debounced to one pass ~0.3s after the
//      last trigger and throttled to one pass per 0.75s, so scrolling and
//      ComponentKit re-mounts are picked up without the scan ever running
//      inside layout or calling layout itself.
//
// Honest limitation: ComponentKit gives no public API for a text
// component's exact glyph rect, so the badge position is computed from
// the measured width of the name (and the text before it) in the view's
// font. If a hosting view's frame is much wider than its text and the
// text is centred (the profile header), the badge is placed as if the
// text were centred; if that guess is wrong it can sit too far right.
// The Settings self-test (see FBPSettingsController.m) shows the same
// badge next to the stored name in UIKit: if that shows and the
// feed/profile one does not, the tweak is loaded and the problem is
// Facebook's rendering layer, not the toggle or the stored name.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

// Tag for the badge image view, found again with -viewWithTag: rather than
// re-created, so repeated scans cannot stack duplicate badges.
static const NSInteger kFBPVerifiedBadgeTag = 0xFB01;

// Associated-object keys are no longer needed: the scan throttle lives in
// file statics (see FBPScanWindowForVerifiedBadge / FBPRequestVerifiedBadgeScan).

// Facebook's verified blue, as an approximate RGB triple.
static UIColor *FBPVerifiedBadgeBlue(void) {
    return [UIColor colorWithRed:24.0 / 255.0
                           green:119.0 / 255.0
                            blue:242.0 / 255.0
                           alpha:1.0];
}

/// The stored display name, trimmed, or nil when nothing is entered.
static NSString *FBPVerifiedBadgeTargetName(void) {
    NSString *name = [FBPPrefs.shared stringForKey:FBPKeyFakeVerifiedName];
    name = [name stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return name.length ? name : nil;
}

/// The plain string this label displays. Facebook author/profile names
/// are usually set via attributedText, in which case label.text is
/// nil/empty and checking it alone never matches. Prefer the attributed
/// string when present, otherwise fall back to plain text.
static NSString *FBPVerifiedBadgeLabelText(UILabel *label) {
    NSString *attributed = label.attributedText.string;
    if (attributed.length) return attributed;
    return label.text;
}

/// YES when this view lives inside the tweak's own settings UI, which must
/// never get a badge (its rows show the stored name as a trailing value,
/// and the self-test badge there is drawn by the settings controller).
static BOOL FBPViewIsInOwnSettings(UIView *view) {
    UIViewController *vc = [view _viewControllerForAncestor];
    if (!vc) return NO;
    return [NSStringFromClass([vc class]) containsString:@"FBP"];
}

/// YES when this view lives inside an alert (the name prompt), which must
/// never get a badge either.
static BOOL FBPViewIsInAlert(UIView *view) {
    UIViewController *vc = [view _viewControllerForAncestor];
    if (!vc) return NO;
    return [NSStringFromClass([vc class]) containsString:@"Alert"];
}

static void FBPRemoveVerifiedBadgeFromView(UIView *view) {
    UIView *badge = [view viewWithTag:kFBPVerifiedBadgeTag];
    if (badge) [badge removeFromSuperview];
}

/// Creates the 16x16 blue check on `host` at `point` (host coordinates),
/// or repositions the existing one and brings it to the front. Returns YES
/// only when a badge was newly created, so callers fire their trace
/// exactly once per badge.
static BOOL FBPAttachBadgeAtPoint(UIView *host, CGPoint point) {
    CGFloat badgeSize = 16.0;

    UIImageView *badge = (UIImageView *)[host viewWithTag:kFBPVerifiedBadgeTag];
    if (badge) {
        badge.frame = CGRectMake(point.x, point.y, badgeSize, badgeSize);
        [host bringSubviewToFront:badge];
        return NO;
    }

    UIImage *image = [UIImage systemImageNamed:@"checkmark.seal.fill"];
    if (!image) return NO;

    badge = [[UIImageView alloc] initWithImage:image];
    badge.tag = kFBPVerifiedBadgeTag;
    badge.frame = CGRectMake(point.x, point.y, badgeSize, badgeSize);
    badge.contentMode = UIViewContentModeScaleAspectFit;
    badge.tintColor = FBPVerifiedBadgeBlue();
    badge.userInteractionEnabled = NO;
    badge.accessibilityLabel = @"Fake verified badge (local only)";
    [host addSubview:badge];
    [host bringSubviewToFront:badge];
    return YES;
}

/// The old per-view attach: badge centred vertically in `host` at `badgeX`.
static BOOL FBPAttachBadgeToView(UIView *host, CGFloat badgeX) {
    CGFloat badgeSize = 16.0;
    CGFloat badgeY = (CGRectGetHeight(host.bounds) - badgeSize) / 2.0;
    if (badgeY < 0) badgeY = 0;
    return FBPAttachBadgeAtPoint(host, CGPointMake(badgeX, badgeY));
}

static void FBPApplyVerifiedBadgeToLabel(UILabel *label) {
    // Cheap checks first: the toggle, then the exact name match. Most labels
    // in the app fail one of these and cost nothing more.
    if (!FBPEnabled(FBPKeyFakeVerifiedBadge)) {
        FBPRemoveVerifiedBadgeFromView(label);
        return;
    }
    NSString *targetName = FBPVerifiedBadgeTargetName();
    if (!targetName) {
        FBPRemoveVerifiedBadgeFromView(label);
        return;
    }
    NSString *text = FBPVerifiedBadgeLabelText(label);
    if (!text || text.length > 100 || ![text isEqualToString:targetName]) {
        FBPRemoveVerifiedBadgeFromView(label);
        return;
    }
    if (FBPViewIsInOwnSettings(label) || FBPViewIsInAlert(label)) {
        FBPRemoveVerifiedBadgeFromView(label);
        return;
    }

    // The badge sits just right of the rendered text, so it must not be
    // clipped by the label itself: a badge past the label's right edge
    // (common for centred profile names) would otherwise be cut off.
    label.clipsToBounds = NO;

    // Place the badge just right of the rendered text, vertically centred.
    // The text does not always start at x=0: for centred text it starts at
    // (labelWidth - textWidth) / 2, for right-aligned at
    // labelWidth - textWidth. Measure with the attributed font when one is
    // set, otherwise the label font.
    UIFont *font = label.font ?: [UIFont systemFontOfSize:17];
    if (label.attributedText.length) {
        UIFont *attrFont = [label.attributedText attribute:NSFontAttributeName
                                                   atIndex:0
                                            effectiveRange:NULL];
        if (attrFont) font = attrFont;
    }
    CGFloat textWidth = [text sizeWithAttributes:@{ NSFontAttributeName : font }].width;
    CGFloat labelWidth = CGRectGetWidth(label.bounds);
    CGFloat originX = 0;
    if (label.textAlignment == NSTextAlignmentCenter) {
        originX = (labelWidth - textWidth) / 2.0;
        if (originX < 0) originX = 0;
    } else if (label.textAlignment == NSTextAlignmentRight) {
        originX = labelWidth - textWidth;
        if (originX < 0) originX = 0;
    }
    if (FBPAttachBadgeToView(label, originX + textWidth + 4.0)) {
        FBPTraceFire("verifiedBadge.attached");
    }
}

#pragma mark - Window-level scan (ComponentKit hosting views)

/// The string a view displays, from any source it offers — no class-name
/// gate, because a ComponentKit hosting view need not be a "Text" class.
/// Prefers the real text, then the accessibility label (often the only
/// place a hosting view exposes its painted string).
static NSString *FBPViewDisplayText(UIView *view) {
    if ([view isKindOfClass:UILabel.class]) {
        return FBPVerifiedBadgeLabelText((UILabel *)view);
    }
    if ([view respondsToSelector:@selector(attributedText)]) {
        id attr = [(id)view attributedText];
        if ([attr isKindOfClass:NSAttributedString.class]) {
            NSString *s = ((NSAttributedString *)attr).string;
            if (s.length) return s;
        }
    }
    if ([view respondsToSelector:@selector(text)]) {
        id text = [(id)view text];
        if ([text isKindOfClass:NSString.class] && ((NSString *)text).length) {
            return (NSString *)text;
        }
    }
    NSString *label = view.accessibilityLabel;
    if (label.length) return label;
    return nil;
}

/// YES when `candidate` contains `target` as a standalone name: the
/// character before and after the match must not be alphanumeric, so
/// "Phung The Anh, 2 followers" matches but "Phung The Anh2" or
/// "XPhung The Anh" does not. Long strings (a whole post body that
/// happens to mention the name) are rejected. On success, `outRange`
/// is the match range.
static BOOL FBPNameRangeInString(NSString *candidate, NSString *target,
                                 NSRange *outRange) {
    if (!candidate.length || !target.length) return NO;
    if (candidate.length > 400) return NO;
    NSRange range = [candidate rangeOfString:target];
    if (range.location == NSNotFound) return NO;
    NSCharacterSet *alnum = NSCharacterSet.alphanumericCharacterSet;
    if (range.location > 0 &&
        [alnum characterIsMember:[candidate characterAtIndex:range.location - 1]]) {
        return NO;
    }
    NSUInteger after = NSMaxRange(range);
    if (after < candidate.length &&
        [alnum characterIsMember:[candidate characterAtIndex:after]]) {
        return NO;
    }
    if (outRange) *outRange = range;
    return YES;
}

/// YES when `view` displays the stored name (contains-match, see above).
static BOOL FBPViewMatchesName(UIView *view, NSString *target, NSRange *outRange,
                               NSString * _Nullable *outText) {
    NSString *text = FBPViewDisplayText(view);
    if (!text) return NO;
    NSRange range;
    if (!FBPNameRangeInString(text, target, &range)) return NO;
    if (outRange) *outRange = range;
    if (outText) *outText = text;
    return YES;
}

/// The font a view's text is drawn in, for measuring the name's width.
static UIFont *FBPViewTextFont(UIView *view, NSString *text) {
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        UIFont *font = label.font ?: [UIFont systemFontOfSize:17];
        if (label.attributedText.length) {
            UIFont *attrFont = [label.attributedText attribute:NSFontAttributeName
                                                       atIndex:0
                                                effectiveRange:NULL];
            if (attrFont) font = attrFont;
        }
        return font;
    }
    if ([view respondsToSelector:@selector(attributedText)]) {
        id attr = [(id)view attributedText];
        if ([attr isKindOfClass:NSAttributedString.class] &&
            ((NSAttributedString *)attr).length) {
            UIFont *attrFont = [(NSAttributedString *)attr attribute:NSFontAttributeName
                                                             atIndex:0
                                                      effectiveRange:NULL];
            if (attrFont) return attrFont;
        }
    }
    (void)text;
    return [UIFont systemFontOfSize:17];
}

/// Attaches the badge for one matching view, as a subview of the view's
/// SUPERVIEW — never of the view itself, because the view may be a
/// hosting view whose layer paints the text and whose own subviews would
/// be clipped or ignored. The badge sits 4pt right of the end of the
/// name, vertically centred on the view's frame (superview coordinates).
static void FBPAttachBadgeForMatch(UIView *view, NSString *target,
                                   NSRange range, NSString *text) {
    (void)target; // the match was already verified by the caller
    UIView *superview = view.superview;
    if (!superview || superview.tag == kFBPVerifiedBadgeTag) return;
    // A badge painted onto the view itself by an older build is stale now
    // that badges live on the superview; drop it so it cannot double up.
    FBPRemoveVerifiedBadgeFromView(view);

    UIFont *font = FBPViewTextFont(view, text);
    NSDictionary *attrs = @{ NSFontAttributeName : font };
    CGFloat totalWidth = [text sizeWithAttributes:attrs].width;
    NSString *prefix = [text substringToIndex:NSMaxRange(range)];
    CGFloat prefixWidth = [prefix sizeWithAttributes:attrs].width;

    CGFloat frameWidth = CGRectGetWidth(view.bounds);
    CGFloat originX = 0;
    if ([view isKindOfClass:UILabel.class]) {
        UILabel *label = (UILabel *)view;
        if (label.textAlignment == NSTextAlignmentCenter) {
            originX = (frameWidth - totalWidth) / 2.0;
        } else if (label.textAlignment == NSTextAlignmentRight) {
            originX = frameWidth - totalWidth;
        }
    } else if (frameWidth > totalWidth + 60.0) {
        // A hosting view much wider than its text: the profile header
        // centres its name, so centre the text the same way. Tight
        // frames (the common case) take the left-aligned branch, where
        // this heuristic is a no-op because originX would be ~0 anyway.
        originX = (frameWidth - totalWidth) / 2.0;
    }
    if (originX < 0) originX = 0;

    CGFloat badgeX = CGRectGetMinX(view.frame) + originX + prefixWidth + 4.0;
    CGFloat badgeY = CGRectGetMinY(view.frame) +
                     (CGRectGetHeight(view.frame) - 16.0) / 2.0;
    if (badgeY < CGRectGetMinY(view.frame)) badgeY = CGRectGetMinY(view.frame);

    // The badge must not be clipped by its host, but a scroll/collection
    // view clips for a reason (its content scrolls under its bounds), so
    // leave those alone — the badge sits inside their bounds in practice.
    if (![superview isKindOfClass:UIScrollView.class] &&
        ![superview isKindOfClass:UICollectionViewCell.class] &&
        ![superview isKindOfClass:UITableViewCell.class]) {
        superview.clipsToBounds = NO;
    }
    if (FBPAttachBadgeAtPoint(superview, CGPointMake(badgeX, badgeY))) {
        FBPTraceFire("verifiedBadge.attached.superview");
    }
}

/// The foreground key window, following the pattern FBPReelsDownloader
/// already uses (connected scenes, foreground-active, key window).
static UIWindow *FBPVerifiedBadgeKeyWindow(void) {
    for (UIScene *scene in UIApplication.sharedApplication.connectedScenes) {
        if (scene.activationState != UISceneActivationStateForegroundActive) continue;
        if (![scene isKindOfClass:UIWindowScene.class]) continue;
        for (UIWindow *window in ((UIWindowScene *)scene).windows) {
            if (window.isKeyWindow) return window;
        }
    }
    return nil;
}

/// One full pass over the key window. Collects matching views first and
/// only then attaches badges, keeping the deepest match in each ancestor
/// chain (a cell whose summary contains the name must not badge when its
/// inner text view already matches). Also sweeps stale badges: a badge
/// whose host no longer has a matching view is removed, unless it lives
/// inside the tweak's own settings (the self-test badge) or inside a
/// UILabel (the fast path owns those).
static void FBPScanWindowForVerifiedBadge(void) {
    static CFAbsoluteTime lastScan = 0;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - lastScan < 0.75) return;
    lastScan = now;

    UIWindow *window = FBPVerifiedBadgeKeyWindow();
    if (!window) return;

    BOOL enabled = FBPEnabled(FBPKeyFakeVerifiedBadge);
    NSString *target = enabled ? FBPVerifiedBadgeTargetName() : nil;

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
    NSMutableArray<UIView *> *matches = [NSMutableArray array];
    NSMutableArray<NSValue *> *matchRanges = [NSMutableArray array];
    NSMutableArray<NSString *> *matchTexts = [NSMutableArray array];
    NSMutableArray<UIView *> *badgeHosts = [NSMutableArray array];
    NSInteger visited = 0;

    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (++visited > 1500) break;
        if (view.tag == kFBPVerifiedBadgeTag) continue; // never scan a badge
        // The tweak's own settings UI: the self-test badge lives here and
        // the rows show the stored name — never scan or sweep this subtree.
        if ([NSStringFromClass([view class]) containsString:@"FBP"]) continue;
        if (!view.window) continue;

        // Record badge hosts for the stale sweep (not UILabels: the fast
        // path owns badges inside labels).
        if (![view isKindOfClass:UILabel.class]) {
            for (UIView *sub in view.subviews) {
                if (sub.tag == kFBPVerifiedBadgeTag) { [badgeHosts addObject:view]; break; }
            }
        }

        if (!target) {
            // Cleanup-only pass: no matching, just sweep stale badges below.
            // (Still descend into subviews.)
        } else if (CGRectGetWidth(view.frame) <= 0 || CGRectGetHeight(view.frame) <= 0) {
            // Not laid out yet; its didMoveToWindow / cell layout will
            // trigger a later pass. Still descend: children may be laid out.
        } else if (![view isKindOfClass:UILabel.class]) {
            // UILabels are owned by the fast path; every other view is a
            // scan candidate, whatever its class name.
            NSRange range;
            NSString *text = nil;
            if (FBPViewMatchesName(view, target, &range, &text)) {
                if (FBPViewIsInOwnSettings(view) || FBPViewIsInAlert(view)) {
                    // Never badge inside settings or the name prompt.
                } else if (matches.count < 20) {
                    [matches addObject:view];
                    [matchRanges addObject:[NSValue valueWithRange:range]];
                    [matchTexts addObject:text];
                }
            }
        }

        for (UIView *sub in view.subviews) [stack addObject:sub];
    }

    // Keep only the deepest match in each ancestor chain.
    NSMutableArray<UIView *> *kept = [NSMutableArray array];
    NSMutableArray<NSValue *> *keptRanges = [NSMutableArray array];
    NSMutableArray<NSString *> *keptTexts = [NSMutableArray array];
    NSMutableSet<UIView *> *wantedHosts = [NSMutableSet set];
    for (NSUInteger i = 0; i < matches.count; i++) {
        UIView *candidate = matches[i];
        BOOL hasMatchingDescendant = NO;
        for (NSUInteger j = 0; j < matches.count; j++) {
            if (i == j) continue;
            UIView *other = matches[j];
            if ([other isDescendantOfView:candidate]) { hasMatchingDescendant = YES; break; }
        }
        if (hasMatchingDescendant) continue;
        [kept addObject:candidate];
        [keptRanges addObject:matchRanges[i]];
        [keptTexts addObject:matchTexts[i]];
        if (candidate.superview) [wantedHosts addObject:candidate.superview];
    }

    for (NSUInteger i = 0; i < kept.count; i++) {
        FBPAttachBadgeForMatch(kept[i], target, keptRanges[i].rangeValue, keptTexts[i]);
    }

    // Stale sweep: drop badges whose host is not wanted by any kept match.
    for (UIView *host in badgeHosts) {
        if (![wantedHosts containsObject:host]) FBPRemoveVerifiedBadgeFromView(host);
    }
}

/// Debounced scan request: layout and mount events arrive in bursts, and
/// the scan must never run inside layout. Coalesces them into one pass
/// ~0.3s after the last trigger.
static void FBPRequestVerifiedBadgeScan(void) {
    static BOOL pending = NO;
    if (pending) return;
    pending = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        pending = NO;
        FBPScanWindowForVerifiedBadge();
    });
}

%group FBPVerifiedBadge

%hook UILabel

- (void)setText:(NSString *)text {
    %orig;
    FBPApplyVerifiedBadgeToLabel(self);
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
    %orig;
    FBPApplyVerifiedBadgeToLabel(self);
}

- (void)layoutSubviews {
    %orig;
    FBPApplyVerifiedBadgeToLabel(self);
}

%end

// Every ComponentKit cell in the app is a UICollectionViewCell
// (FBComponentHostingCollectionViewCell, "the feed's included"), so cell
// layout is one of the two scan triggers — including reused cells.
%hook UICollectionViewCell

- (void)layoutSubviews {
    %orig;
    FBPRequestVerifiedBadgeScan();
}

%end

// A view mounted outside a collection cell — a profile-header view, for
// example — triggers a scan when it appears in a window. The scan itself
// is deferred, so this hook does no hierarchy work inline and its cost
// while a screen mounts is one flag check.
%hook UIView

- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    if (self.tag == kFBPVerifiedBadgeTag) return; // our own badge: ignore
    FBPRequestVerifiedBadgeScan();
}

%end

%end // FBPVerifiedBadge

void FBPInitVerifiedBadgeHooks(void) {
    FBP_ONCE(gVerifiedBadge) {
        %init(FBPVerifiedBadge);
        FBPLogOnce(@"verified badge: UILabel fast path + window-level superview scan installed (local only)");
    }
}
