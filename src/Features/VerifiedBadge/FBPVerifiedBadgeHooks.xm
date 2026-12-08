// Local-only cosmetic verified badge (NOT real Meta verification).
//
// When the toggle is on and the user has entered their exact Facebook
// display name in Settings > Appearance, this draws a blue check badge
// immediately after that name wherever it appears — i.e. on the user's own
// posts, comments and profile header. It is purely on-device: nothing is
// sent to Facebook, no account state changes, and nobody on another device
// sees it.
//
// What the on-device log of build #5 (commit 9fe21fb, exported 11:35
// 08/12/26) proved, and what this version fixes:
//   * The only badge fire in every build #5 launch was
//     "verifiedBadge.attached" — the UILabel fast path — once per launch,
//     ~8s after launch. "verifiedBadge.attached.superview" NEVER fired:
//     the window scan never attached a badge at all.
//   * The badge the user saw was only the navigation title ("Phung The
//     Anh" alone at the top of the Following list). Profile main name,
//     feed post header ("Phung The Anh đã cập nhật ảnh đại diện...") and
//     comment header ("Phung The Anh · 1 ngày · Tác giả") never badged.
//   * Root cause 1 — the "FBP" substring guard: both the scan's subtree
//     skip and FBPViewIsInOwnSettings used containsString:@"FBP".
//     Facebook's own classes FBProfile / FBPost / FBPage / FBPhoto all
//     contain "FBP", so the scan pruned the whole profile/post/page
//     subtree and the settings check excluded those screens entirely.
//     Fixed with FBPClassIsTweakClass: tweak classes are "FBP" + an
//     UPPERCASE word (FBPSettings), Facebook's are "FB" + "P..." with a
//     lowercase 4th character (FBProfile).
//   * Root cause 2 — exact-match UILabel fast path: feed/comment headers
//     are labels whose text STARTS with the name but is longer, and the
//     scan skipped UILabels entirely, so both paths missed them. Fixed:
//     the fast path now uses the same contains-match and places the badge
//     after the name prefix, and the scan runs the fast path on labels
//     it visits.
//   * Root cause 3 — dropped scans: the 0.75s throttle silently dropped
//     requests (didMoveToWindow fires once per mount), and there was no
//     trigger on navigation. Fixed: throttled passes re-arm once, and
//     UIViewController -viewDidAppear: requests a scan.
//   * Root cause 4 — the stale sweep deleted badges on hosts the pass
//     never actually checked (cap / zero frame). Fixed: only hosts
//     match-checked and failed on this pass are swept.
//   * Root cause 5 — the window scan itself never ran (build #6, log
//     exported 12:04 08/12/26): every pass logged
//     "scan visited=1 matches=0". The scan loop pops the key window
//     first, and a UIWindow's .window property is nil (a window is not
//     contained in a window), so the `if (!view.window) continue;`
//     guard skipped the root window AND, because the continue jumps
//     past the descend loop at the bottom, never pushed its subviews —
//     the stack emptied after one view. The UILabel fast path still
//     worked (nav title, Settings self-test), which is why the user
//     saw the badge there and nowhere else. Fixed: the detached-view
//     guard now exempts the root window itself
//     (`view != window && !view.window`). The other two `continue`s
//     in the loop are intentional prunes, not the same bug: a badge
//     view has no subviews, and a tweak-settings subtree can never
//     contain a Facebook name view.
//   * Diagnostics: FBPTraceFire fires once per call site per launch, so
//     it cannot say which view got a badge. Attach and scan-summary
//     lines now go through FBPDiag (class + frame only, never the text).
//
// This version therefore works in three layers:
//   1. The UILabel hooks (fast path, now contains-match).
//   2. A window-level scan over the key window for ANY view whose
//      displayed string — text, attributedText, attributedString,
//      accessibilityLabel or accessibilityValue — CONTAINS the stored
//      name as a standalone name, attaching the badge to that view's
//      SUPERVIEW at the right edge of the name.
//   3. Triggers: UICollectionViewCell -layoutSubviews, UIView
//      -didMoveToWindow, and UIViewController -viewDidAppear:,
//      debounced ~0.3s and throttled to one pass per 0.75s.
//
// Honest limitation: ComponentKit gives no public API for a text
// component's exact glyph rect, so the badge position is computed from
// the measured width of the name (and the text before it) in the view's
// font. If a hosting view's frame is much wider than its text and the
// text is centred (the profile header, whose name view is a
// BKBloksFlexboxView x≈109 y=345 w=329 h=26, len 13 per the LEM profile
// diagnostic in the user's log), the badge is placed as if the text
// were centred; if that guess is wrong it can sit too far right or
// overlap the end of the name.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <objc/runtime.h>

// Tag for the badge image view, found again with -viewWithTag: rather than
// re-created, so repeated scans cannot stack duplicate badges.
static const NSInteger kFBPVerifiedBadgeTag = 0xFB01;

// Forward declaration: the contains-match helper is defined with the
// window scan below, but the UILabel fast path above it needs it too.
static BOOL FBPNameRangeInString(NSString *candidate, NSString *target,
                                 NSRange *outRange);

/// YES when `name` is one of the tweak's own classes. The tweak prefixes
/// its classes "FBP" + an uppercase word (FBPSettings, FBPTable, ...),
/// but Facebook's own classes also contain the substring "FBP" —
/// FBProfile, FBPost, FBPage, FBPhoto all start with "FB" + "P...".
/// A bare containsString:@"FBP" therefore treats every Facebook profile /
/// post / page screen as the tweak's own settings UI and prunes its whole
/// subtree from the scan — which is exactly why build #5 never badged the
/// profile header, while the nav title (whose ancestors are FBTabBar /
/// FBNavigationBar, no "FBP") did badge. The 4th character
/// disambiguates: uppercase for the tweak (FBPSettings), lowercase for
/// Facebook (FBProfile).
static BOOL FBPClassIsTweakClass(NSString *name) {
    if (name.length < 4) return NO;
    if (![name hasPrefix:@"FBP"]) return NO;
    return [[NSCharacterSet uppercaseLetterCharacterSet]
            characterIsMember:[name characterAtIndex:3]];
}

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
    return FBPClassIsTweakClass(NSStringFromClass([vc class]));
}

/// YES when this view lives inside an alert (the name prompt), which must
/// never get a badge either.
static BOOL FBPViewIsInAlert(UIView *view) {
    UIViewController *vc = [view _viewControllerForAncestor];
    if (!vc) return NO;
    return [NSStringFromClass([vc class]) containsString:@"UIAlert"];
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
    // Cheap checks first: the toggle, then the contains-match. Most labels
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
    NSRange nameRange;
    // Contains-match, not exact-match: a feed header reads "Phung The
    // Anh đã cập nhật ảnh đại diện..." and a comment header "Phung The
    // Anh · 1 ngày · Tác giả" — neither equals the name, so the old
    // exact-match fast path rejected them, and the window scan skipped
    // UILabels entirely, so both paths missed them at once.
    if (!text || !FBPNameRangeInString(text, targetName, &nameRange)) {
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

    // Place the badge just right of the NAME, not of the whole text:
    // for a feed header the name is a prefix, so the badge goes after
    // the name's width, vertically centred. The text does not always
    // start at x=0: for centred text it starts at
    // (labelWidth - totalWidth) / 2, for right-aligned at
    // labelWidth - totalWidth.
    UIFont *font = label.font ?: [UIFont systemFontOfSize:17];
    if (label.attributedText.length) {
        UIFont *attrFont = [label.attributedText attribute:NSFontAttributeName
                                                   atIndex:0
                                            effectiveRange:NULL];
        if (attrFont) font = attrFont;
    }
    NSDictionary *attrs = @{ NSFontAttributeName : font };
    CGFloat totalWidth = [text sizeWithAttributes:attrs].width;
    NSString *prefix = [text substringToIndex:NSMaxRange(nameRange)];
    CGFloat prefixWidth = [prefix sizeWithAttributes:attrs].width;
    CGFloat labelWidth = CGRectGetWidth(label.bounds);
    CGFloat originX = 0;
    if (label.textAlignment == NSTextAlignmentCenter) {
        originX = (labelWidth - totalWidth) / 2.0;
        if (originX < 0) originX = 0;
    } else if (label.textAlignment == NSTextAlignmentRight) {
        originX = labelWidth - totalWidth;
        if (originX < 0) originX = 0;
    }
    CGFloat badgeX = originX + prefixWidth + 4.0;
    if (FBPAttachBadgeToView(label, badgeX)) {
        FBPTraceFire("verifiedBadge.attached");
        FBPDiag(@"verifiedBadge", @"attach label %@ frame=(%.0f,%.0f,%.0f,%.0f) badgeX=%.0f",
                NSStringFromClass([label class]),
                CGRectGetMinX(label.frame), CGRectGetMinY(label.frame),
                CGRectGetWidth(label.frame), CGRectGetHeight(label.frame), badgeX);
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
    // ComponentKit/Bloks text views sometimes expose `attributedString`
    // instead of `attributedText`.
    if ([view respondsToSelector:@selector(attributedString)]) {
        id str = [(id)view attributedString];
        if ([str isKindOfClass:NSAttributedString.class]) {
            NSString *s = ((NSAttributedString *)str).string;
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
    id value = view.accessibilityValue;
    if ([value isKindOfClass:NSString.class] && ((NSString *)value).length) {
        return (NSString *)value;
    }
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
    // If a label inside this view already got a badge from the fast path,
    // do not add a second one on the superview next to it.
    if ([view viewWithTag:kFBPVerifiedBadgeTag]) return;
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
        FBPDiag(@"verifiedBadge", @"attach superview %@ view=%@ frame=(%.0f,%.0f,%.0f,%.0f) badge=(%.0f,%.0f)",
                NSStringFromClass([superview class]), NSStringFromClass([view class]),
                CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                CGRectGetWidth(view.frame), CGRectGetHeight(view.frame), badgeX, badgeY);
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
    static BOOL retryPending = NO;
    CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
    if (now - lastScan < 0.75) {
        // Throttled — but a dropped request is a lost scan: a screen that
        // mounted inside this window would never be re-scanned, because
        // didMoveToWindow only fires once per mount. Re-arm once instead
        // of dropping it.
        if (!retryPending) {
            retryPending = YES;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.8 * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                retryPending = NO;
                FBPScanWindowForVerifiedBadge();
            });
        }
        return;
    }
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
        if (++visited > 4000) break;
        if (view.tag == kFBPVerifiedBadgeTag) continue; // never scan a badge
        // The tweak's own settings UI: the self-test badge lives here and
        // the rows show the stored name — never scan or sweep this subtree.
        // NOTE: this must be the tweak-class check, NOT containsString:@"FBP":
        // Facebook's FBProfile/FBPost/FBPage views all contain "FBP" and
        // the old check pruned their entire subtrees from the scan.
        if (FBPClassIsTweakClass(NSStringFromClass([view class]))) continue;
        // A view not in any window has nothing on screen — except the
        // root window itself: a UIWindow's .window is nil (a window is
        // not contained in a window), so gating on !view.window alone
        // prunes the whole tree at the first pop and the scan visits
        // exactly 1 view (build #6 log: "scan visited=1 matches=0").
        // Every `continue` above also skips the descend loop below, so
        // they must stay intentional prunes only: a badge has no
        // subviews, and a tweak-settings subtree never holds Facebook
        // content. This guard is the only one that must let the root
        // through, because the root IS the tree.
        if (view != window && !view.window) continue;

        if (!target) {
            // Cleanup-only pass: no matching, just sweep stale badges below.
            // (Still descend into subviews.)
            for (UIView *sub in view.subviews) {
                if (sub.tag == kFBPVerifiedBadgeTag) { [badgeHosts addObject:view]; break; }
            }
        } else if (CGRectGetWidth(view.frame) <= 0 || CGRectGetHeight(view.frame) <= 0) {
            // Not laid out yet; its didMoveToWindow / cell layout will
            // trigger a later pass. Still descend: children may be laid out.
        } else if ([view isKindOfClass:UILabel.class]) {
            // UILabels are owned by the fast path, but the scan is the
            // second chance for labels whose text was set before the
            // toggle went on or whose layout never re-fired: run it here.
            FBPApplyVerifiedBadgeToLabel((UILabel *)view);
        } else {
            // Every other view is a scan candidate, whatever its class name.
            NSRange range;
            NSString *text = nil;
            if (FBPViewMatchesName(view, target, &range, &text)) {
                if (FBPViewIsInOwnSettings(view) || FBPViewIsInAlert(view)) {
                    // Never badge inside settings or the name prompt.
                } else if (matches.count < 40) {
                    [matches addObject:view];
                    [matchRanges addObject:[NSValue valueWithRange:range]];
                    [matchTexts addObject:text];
                }
            } else {
                // Match-checked and failed, and it currently carries a
                // badge: a stale-badge candidate. Only views actually
                // checked on this pass are swept — a host the pass never
                // reached (cap, zero frame) keeps its badge instead of
                // having it deleted by a pass that never saw it.
                for (UIView *sub in view.subviews) {
                    if (sub.tag == kFBPVerifiedBadgeTag) { [badgeHosts addObject:view]; break; }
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
    // Only hosts actually match-checked on this pass are in badgeHosts now,
    // so a host the pass never reached keeps its badge.
    for (UIView *host in badgeHosts) {
        if (![wantedHosts containsObject:host]) FBPRemoveVerifiedBadgeFromView(host);
    }

    // Diagnostics: what this pass actually saw. The attach lines above say
    // which view got a badge; this line says whether the scan ran and
    // matched at all — the two facts build #5's log could not distinguish
    // (its only marker, FBPTraceFire, fires once per call site per launch).
    // Zero-match passes are logged at most once per 30s so scrolling does
    // not flood the log. No text content is ever logged, only counts.
    if (kept.count > 0) {
        FBPDiag(@"verifiedBadge", @"scan visited=%ld matches=%lu kept=%lu",
                (long)visited, (unsigned long)matches.count, (unsigned long)kept.count);
    } else if (target) {
        static CFAbsoluteTime lastZeroLog = 0;
        if (now - lastZeroLog > 30.0) {
            lastZeroLog = now;
            FBPDiag(@"verifiedBadge", @"scan visited=%ld matches=0", (long)visited);
        }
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

// Navigating to a screen (profile, feed post, comments) mounts its views;
// a scan right after it appears catches text that was not set when the
// views first moved to a window, and re-scans after a screen that the
// throttle dropped. The scan itself is debounced, so this costs one flag
// check per appearance.
%hook UIViewController

- (void)viewDidAppear:(BOOL)animated {
    %orig;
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
