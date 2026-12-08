// Local-only cosmetic verified badge (NOT real Meta verification).
//
// When the toggle is on and the user has entered their exact Facebook
// display name in Settings > Appearance, this draws a blue check badge
// immediately after that name wherever it appears as a plain UILabel —
// i.e. on the user's own posts and comments. It is purely on-device:
// nothing is sent to Facebook, no account state changes, and nobody on
// another device sees it.
//
// Facebook usually renders author names via attributedText, so the hook
// checks label.attributedText.string as well as label.text; a label whose
// text is nil/empty but whose attributed string equals the stored name
// still gets the badge.
//
// Honest limitation: Facebook renders author names via ComponentKit and
// there is no stable author-label class to hook, so this is a best-effort
// name-label heuristic — a UILabel whose text equals the stored name
// exactly. It may miss names rendered in a custom view, and it needs the
// exact display name (case, accents and spacing) to match.
// If it does not show, check the name first, then relaunch Facebook.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

// Tag for the badge image view, found again with -viewWithTag: rather than
// re-created, so repeated layout passes cannot stack duplicate badges.
static const NSInteger kFBPVerifiedBadgeTag = 0xFB01;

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

/// YES when this label lives inside the tweak's own settings UI, which must
/// never get a badge (its rows show the stored name as a trailing value).
static BOOL FBPLabelIsInOwnSettings(UILabel *label) {
    UIViewController *vc = [label _viewControllerForAncestor];
    if (!vc) return NO;
    return [NSStringFromClass([vc class]) containsString:@"FBP"];
}

static void FBPRemoveVerifiedBadgeFromLabel(UILabel *label) {
    UIView *badge = [label viewWithTag:kFBPVerifiedBadgeTag];
    if (badge) [badge removeFromSuperview];
}

static void FBPApplyVerifiedBadgeToLabel(UILabel *label) {
    // Cheap checks first: the toggle, then the exact name match. Most labels
    // in the app fail one of these and cost nothing more.
    if (!FBPEnabled(FBPKeyFakeVerifiedBadge)) {
        FBPRemoveVerifiedBadgeFromLabel(label);
        return;
    }
    NSString *targetName = FBPVerifiedBadgeTargetName();
    if (!targetName) {
        FBPRemoveVerifiedBadgeFromLabel(label);
        return;
    }
    NSString *text = FBPVerifiedBadgeLabelText(label);
    if (!text || text.length > 100 || ![text isEqualToString:targetName]) {
        FBPRemoveVerifiedBadgeFromLabel(label);
        return;
    }
    if (FBPLabelIsInOwnSettings(label)) {
        FBPRemoveVerifiedBadgeFromLabel(label);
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
    CGFloat badgeSize = 16.0;
    CGFloat badgeX = originX + textWidth + 4.0;
    CGFloat badgeY = (CGRectGetHeight(label.bounds) - badgeSize) / 2.0;
    if (badgeY < 0) badgeY = 0;

    UIImageView *badge = (UIImageView *)[label viewWithTag:kFBPVerifiedBadgeTag];
    if (badge) {
        badge.frame = CGRectMake(badgeX, badgeY, badgeSize, badgeSize);
        return;
    }

    UIImage *image = [UIImage systemImageNamed:@"checkmark.seal.fill"];
    if (!image) return;

    badge = [[UIImageView alloc] initWithImage:image];
    badge.tag = kFBPVerifiedBadgeTag;
    badge.frame = CGRectMake(badgeX, badgeY, badgeSize, badgeSize);
    badge.contentMode = UIViewContentModeScaleAspectFit;
    badge.tintColor = FBPVerifiedBadgeBlue();
    badge.userInteractionEnabled = NO;
    badge.accessibilityLabel = @"Fake verified badge (local only)";
    [label addSubview:badge];
    FBPTraceFire("verifiedBadge.attached");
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

%end // FBPVerifiedBadge

void FBPInitVerifiedBadgeHooks(void) {
    FBP_ONCE(gVerifiedBadge) {
        %init(FBPVerifiedBadge);
        FBPLogOnce(@"verified badge: UILabel name-label hook installed (local only)");
    }
}
