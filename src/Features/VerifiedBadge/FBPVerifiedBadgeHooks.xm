// Local-only cosmetic verified badge (NOT real Meta verification).
//
// When the toggle is on and the user has entered their exact Facebook
// display name in Settings > Appearance, this draws a blue check badge
// immediately after that name wherever it appears as a plain UILabel —
// i.e. on the user's own posts and comments. It is purely on-device:
// nothing is sent to Facebook, no account state changes, and nobody on
// another device sees it.
//
// Honest limitation: Facebook renders author names via ComponentKit and
// there is no stable author-label class to hook, so this is a best-effort
// name-label heuristic — a UILabel whose text equals the stored name
// exactly. It may miss names rendered as attributed text in a custom view,
// and it needs the exact display name (case, accents and spacing) to match.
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
    NSString *text = label.text;
    if (!text || text.length > 100 || ![text isEqualToString:targetName]) {
        FBPRemoveVerifiedBadgeFromLabel(label);
        return;
    }
    if (FBPLabelIsInOwnSettings(label)) {
        FBPRemoveVerifiedBadgeFromLabel(label);
        return;
    }

    // Place the badge just right of the rendered text, vertically centred.
    UIFont *font = label.font ?: [UIFont systemFontOfSize:17];
    CGFloat textWidth = [text sizeWithAttributes:@{ NSFontAttributeName : font }].width;
    CGFloat badgeSize = 16.0;
    CGFloat badgeX = textWidth + 4.0;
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
    FBPTraceFire(@"verifiedBadge.attached");
}

%group FBPVerifiedBadge

%hook UILabel

- (void)setText:(NSString *)text {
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
