// Local-only cosmetic verified badge (NOT real Meta verification).
//
// When the toggle is on and the user has entered their exact Facebook
// display name in Settings > Appearance, this draws a blue check badge
// immediately after that name wherever it appears — i.e. on the user's own
// posts, comments and profile header. It is purely on-device: nothing is
// sent to Facebook, no account state changes, and nobody on another device
// sees it.
//
// Why a plain UILabel hook is not enough (verified 2026-12-08, after the
// attributed-text fix still showed nothing on the profile header):
// Facebook's feed and profile are ComponentKit surfaces. The codebase
// itself says so — FBPConfirmHooks.xm: "Facebook's UI is ComponentKit-
// generated, so the concrete button classes are mangled and change
// between builds", FBPChromeHooks.xm: the top bar and wordmark are
// ComponentKit views, and FBPSidebarHooks.xm: "Every ComponentKit cell
// in the app goes through [FBComponentHostingCollectionViewCell], the
// feed's included". A ComponentKit text component (CKTextComponent /
// Texture ASTextNode) draws its attributed string straight into the
// view's layer with CoreText — there is NO UILabel holding the name at
// all, so hooking UILabel -setText:/-setAttributedText: can never fire
// for feed/profile author names, however the text is set. That is why
// Settings (real UIKit) showed the name correctly while the profile
// header (ComponentKit) never got a badge.
//
// So this file now works three ways, all gated on the same exact-name
// match against the stored FBPKeyFakeVerifiedName:
//   1. The UILabel hooks (fast path for any real UILabel in the app).
//   2. A hierarchy scan driven by UICollectionViewCell -layoutSubviews —
//      the host of every ComponentKit cell — which finds ComponentKit /
//      Texture text views (views exposing -attributedText, or a text/
//      component class whose accessibilityLabel is exactly the name)
//      and attaches the badge to the text view itself.
//   3. UIView -didMoveToWindow, so a text view mounted outside a
//      collection cell (e.g. a profile-header view) is checked when it
//      appears, not only when a cell lays out.
//
// Honest limitation: ComponentKit gives no public API for a text
// component's exact glyph rect, so the badge is placed right of the
// measured text (or the view's own width when no attributed string is
// exposed). CK text components are sized tight to their text, so that
// is normally the right spot, but a view whose frame is wider than its
// text could place the badge too far right. If it does not show, check
// the name first, then relaunch Facebook.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

// Tag for the badge image view, found again with -viewWithTag: rather than
// re-created, so repeated layout passes cannot stack duplicate badges.
static const NSInteger kFBPVerifiedBadgeTag = 0xFB01;

// Associated-object key for the per-cell scan throttle (see below).
static char kFBPVerifiedBadgeLastScanKey;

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
/// never get a badge (its rows show the stored name as a trailing value).
static BOOL FBPViewIsInOwnSettings(UIView *view) {
    UIViewController *vc = [view _viewControllerForAncestor];
    if (!vc) return NO;
    return [NSStringFromClass([vc class]) containsString:@"FBP"];
}

static void FBPRemoveVerifiedBadgeFromView(UIView *view) {
    UIView *badge = [view viewWithTag:kFBPVerifiedBadgeTag];
    if (badge) [badge removeFromSuperview];
}

/// Same removal, but only among the view's direct subviews: viewWithTag:
/// searches the whole subtree, so calling it on every node of a scan
/// would cost O(n^2). Used by the scan's stale-badge sweep.
static void FBPRemoveBadgeFromDirectSubviews(UIView *view) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == kFBPVerifiedBadgeTag) [sub removeFromSuperview];
    }
}

/// Creates the 16x16 blue check on `host` at `badgeX`, or repositions the
/// existing one. Returns YES only when a badge was newly created, so
/// callers fire their trace exactly once per badge.
static BOOL FBPAttachBadgeToView(UIView *host, CGFloat badgeX) {
    CGFloat badgeSize = 16.0;
    CGFloat badgeY = (CGRectGetHeight(host.bounds) - badgeSize) / 2.0;
    if (badgeY < 0) badgeY = 0;

    UIImageView *badge = (UIImageView *)[host viewWithTag:kFBPVerifiedBadgeTag];
    if (badge) {
        badge.frame = CGRectMake(badgeX, badgeY, badgeSize, badgeSize);
        return NO;
    }

    UIImage *image = [UIImage systemImageNamed:@"checkmark.seal.fill"];
    if (!image) return NO;

    badge = [[UIImageView alloc] initWithImage:image];
    badge.tag = kFBPVerifiedBadgeTag;
    badge.frame = CGRectMake(badgeX, badgeY, badgeSize, badgeSize);
    badge.contentMode = UIViewContentModeScaleAspectFit;
    badge.tintColor = FBPVerifiedBadgeBlue();
    badge.userInteractionEnabled = NO;
    badge.accessibilityLabel = @"Fake verified badge (local only)";
    [host addSubview:badge];
    return YES;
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
    if (FBPViewIsInOwnSettings(label)) {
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

#pragma mark - ComponentKit / Texture text views (no UILabel)

/// YES when `view` could be a text view that is not a UILabel: it exposes
/// an attributed string (ASTextNode-style views do), or its class looks
/// like a text/component/node view. The class-name gate keeps plain
/// containers (whose accessibilityLabel may be a whole sentence) out.
static BOOL FBPViewCouldBeTextView(UIView *view) {
    if ([view respondsToSelector:@selector(attributedText)]) return YES;
    NSString *className = NSStringFromClass([view class]);
    return [className containsString:@"Text"] ||
           [className containsString:@"Label"] ||
           [className containsString:@"Component"] ||
           [className containsString:@"Node"];
}

/// The plain string a non-UILabel text view displays, or nil. ComponentKit
/// text views draw their attributed string into the layer but still expose
/// it (or, failing that, the exact name as their accessibilityLabel).
static NSString *FBPVerifiedBadgeTextViewText(UIView *view) {
    if ([view respondsToSelector:@selector(attributedText)]) {
        NSAttributedString *attr = [(id)view attributedText];
        if (attr.string.length) return attr.string;
    }
    NSString *label = view.accessibilityLabel;
    if (label.length) return label;
    return nil;
}

static void FBPApplyVerifiedBadgeToTextView(UIView *view) {
    if (!FBPEnabled(FBPKeyFakeVerifiedBadge)) {
        FBPRemoveVerifiedBadgeFromView(view);
        return;
    }
    NSString *targetName = FBPVerifiedBadgeTargetName();
    if (!targetName) {
        FBPRemoveVerifiedBadgeFromView(view);
        return;
    }
    if (!FBPViewCouldBeTextView(view)) {
        FBPRemoveVerifiedBadgeFromView(view);
        return;
    }
    NSString *text = FBPVerifiedBadgeTextViewText(view);
    if (!text || text.length > 100 || ![text isEqualToString:targetName]) {
        FBPRemoveVerifiedBadgeFromView(view);
        return;
    }
    if (FBPViewIsInOwnSettings(view)) {
        FBPRemoveVerifiedBadgeFromView(view);
        return;
    }

    // CK text components are laid out tight to their text, so the view's
    // own width is the fallback; when an attributed string is exposed,
    // measure it with its font instead (more exact when the frame is
    // padded). The badge is a subview of the text view with clipping off,
    // so it rides along when the cell is reused or removed.
    view.clipsToBounds = NO;
    CGFloat textWidth = CGRectGetWidth(view.bounds);
    if ([view respondsToSelector:@selector(attributedText)]) {
        NSAttributedString *attr = [(id)view attributedText];
        if (attr.length) {
            UIFont *font = [UIFont systemFontOfSize:17];
            UIFont *attrFont = [attr attribute:NSFontAttributeName
                                       atIndex:0
                                effectiveRange:NULL];
            if (attrFont) font = attrFont;
            textWidth = [attr.string sizeWithAttributes:@{ NSFontAttributeName : font }].width;
        }
    }
    if (FBPAttachBadgeToView(view, textWidth + 4.0)) {
        FBPTraceFire("verifiedBadge.attached.textView");
    }
}

#pragma mark - Hierarchy scan (ComponentKit cells)

/// Walks one collection cell's subtree looking for the stored name, in a
/// UILabel or in a ComponentKit/Texture text view. Triggered from the
/// cell's layout, which is also how a ComponentKit re-mount or a reused
/// cell (now showing somebody else's name) is noticed — the scan removes
/// stale badges as well as adding missing ones.
///
/// Throttled to once per 0.75s per cell and capped at 400 views: layout
/// fires constantly while scrolling, and a scan must never cost more
/// than the layout that triggered it.
static void FBPScanCellForVerifiedBadge(UICollectionViewCell *cell) {
    if (!cell.window) return;
    if (FBPViewIsInOwnSettings(cell)) return;

    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    NSNumber *last = objc_getAssociatedObject(cell, &kFBPVerifiedBadgeLastScanKey);
    if (last && now - last.doubleValue < 0.75) return;
    objc_setAssociatedObject(cell, &kFBPVerifiedBadgeLastScanKey, @(now),
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:cell];
    NSInteger visited = 0;
    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (++visited > 400) break;

        if ([view isKindOfClass:UILabel.class]) {
            FBPApplyVerifiedBadgeToLabel((UILabel *)view);
        } else if (FBPViewCouldBeTextView(view)) {
            FBPApplyVerifiedBadgeToTextView(view);
        } else {
            // A reused container can keep a stale badge from a previous
            // occupant; drop it if this view is not a matching text view.
            FBPRemoveBadgeFromDirectSubviews(view);
        }
        for (UIView *sub in view.subviews) [stack addObject:sub];
    }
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
// (FBComponentHostingCollectionViewCell, "the feed's included"), so this
// one hook drives the scan for feed posts, comments and profile sections
// alike, including reused cells.
%hook UICollectionViewCell

- (void)layoutSubviews {
    %orig;
    FBPScanCellForVerifiedBadge(self);
}

%end

// A text view mounted outside a collection cell — a profile-header view,
// for example — is checked when it appears in a window. Cheap on purpose:
// the toggle/name/class gates run before any string is read.
%hook UIView

- (void)didMoveToWindow {
    %orig;
    if (!self.window) return;
    if ([self isKindOfClass:UILabel.class]) return; // label hooks cover it
    if (!FBPEnabled(FBPKeyFakeVerifiedBadge)) return;
    if (!FBPVerifiedBadgeTargetName()) return;
    if (FBPViewIsInOwnSettings(self)) return;
    if (!FBPViewCouldBeTextView(self)) return;
    FBPApplyVerifiedBadgeToTextView(self);
}

%end

%end // FBPVerifiedBadge

void FBPInitVerifiedBadgeHooks(void) {
    FBP_ONCE(gVerifiedBadge) {
        %init(FBPVerifiedBadge);
        FBPLogOnce(@"verified badge: UILabel + ComponentKit text-view hooks installed (local only)");
    }
}
