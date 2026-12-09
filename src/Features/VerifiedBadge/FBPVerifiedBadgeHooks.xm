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
//   * Root cause 6 — badge POSITION (build #6, screenshots 12:23
//     08/12/26): the badge now appears, but in the wrong place, and
//     twice on post headers. Measured from the screenshots (screen is
//     430pt wide): the post header got two badges, one at the right
//     place (x=220pt, right after the name) and one ~80pt too far
//     right (x=300pt); the comment got one badge with the right x but
//     on the URL line instead of the name's line; the profile name
//     (rendered 165pt wide) got its badge 48pt short, on top of
//     "Anh" (x=253pt instead of ~301pt). Four separate errors:
//     (a) widths were measured with ONE font — the font at index 0
//     of the attributed string — for the whole string, so a 24pt
//     profile name was measured at the 17pt fallback (118pt instead
//     of 165pt); (b) the badge was centred vertically on the whole
//     (multi-line) view instead of on the name's own line; (c) centred
//     text was assumed centred in the hosting view's frame, but a
//     Bloks hosting view's frame is not its text's layout container
//     — the profile name is centred on the screen, not in its
//     329pt-wide view; (d) the same header is rendered by two
//     parallel text views and the old per-view tag check could not
//     see the other view's badge, so the header got two. Fixed:
//     the badge is now placed from the name's actual glyph rect,
//     laid out with TextKit from the attributed string's own
//     per-run fonts (looked up on the view, a descendant text view,
//     or the text layer — never a hardcoded 17pt when a real font
//     is available), on the name's own line; and a second badge is
//     never created on the same line as an existing one — if the
//     existing one is misplaced, it is removed and the correct one
//     takes its place.
//   * Root cause 7 — badge size and two remaining position errors
//     (build #10, screenshots 13:21-13:22 08/12/26): the profile
//     main name is now correct — one badge, right after the name —
//     but (a) the badge is a bit small: it was a fixed 16x16
//     whatever the name font; (b) the post header badge still sits
//     ON the end of "Anh", a few points too far left; (c) the
//     comment badge sits at the start of the URL line, not after
//     the name on the first line. Causes: (a) fixed size; (b) the
//     geometry's endX came from the glyphs' INK rect (or the next
//     glyph's location) — the ink right edge of the last glyph is
//     a few points short of the name's true advance end; (c) the
//     fallback path centred the badge on the WHOLE multi-line
//     label, which lands between lines / on the second line, and
//     the geometry returned the ink rect's midY instead of the
//     line fragment's used-rect midY. Fixed: the badge side now
//     scales with the name font (20pt at 17pt, 24pt at 24pt,
//     clamped 20-24); endX is the max of the next-glyph location
//     and startX + the name's measured advance width (same
//     per-run fonts); lineMidY comes from the name line's used
//     rect; the fallback path centres on the first line's height
//     and measures the name with its own fonts; and the dedupe
//     now compares badge CENTRES (it used to compare a centre
//     with a top-left point, so it almost never matched).
//   * Root cause 8 — wrong FONT SOURCE, text inset, parasitic
//     matches, cross-subtree duplicates (build #11, screenshots
//     13:49 + log exported 13:57 08/12/26). The profile main name
//     is correct (font=24, nameW=170) and must not change; the
//     other surfaces are still wrong, for four separate reasons,
//     all visible in the log's attach lines:
//     (a) the font is the BODY font, not the name run's bold font:
//     post header logs font=15 nameW=106, comment font=13 nameW=92
//     — the resolver fell through to the plain-string fallback
//     (view.font) because the layer lookup only checked
//     `attributedString` (cap 32) and never `attributedText` or a
//     CATextLayer's `string`, so the real rich-text string — with
//     the bold name run — was never found. (b) font=0: the top bar
//     logs font=0 nameW=83 for a ~107pt name — its attributed
//     string carries the font as a CoreText font
//     (kCTFontAttributeName), not NSFontAttributeName, so the
//     lookup found nothing and the string measured at the ~12pt
//     default; the badge landed ~24pt short, on top of "h".
//     (c) the comment's text starts ~27pt inside its container
//     (frame 197x19 in a superview starting ~34pt on screen, text
//     from ~61pt), but the code assumed the text starts at the
//     view's left edge, so its badge sat ~26pt short; the text is
//     painted by a layer, and the layer's frame within the view IS
//     that inset. (d) parasitic matches: a 44x44 touch component
//     (nameW=119, badge at (121,86)), a 54x46 announcing control
//     (nameW=126, badge (130,10)) and a 40x40 plain view (nameW=119,
//     badge (513,93) — off the 430pt screen) all matched via an
//     accessibility label that DESCRIBES the post/comment, not text
//     they render; the 54x46 one is the comment's second badge.
//     The dedupe could not see it either: it searched the host
//     plus two ancestors, but the comment's two badges live in
//     different subtrees whose common ancestor is the cell.
//     Fixed: the resolver now (i) reads the font at the name range
//     via NSFontAttributeName AND kCTFontAttributeName, and
//     normalises a font-less string with the best-guess font on
//     the name range before measuring; (ii) looks for the layer's
//     string under `attributedString`, `attributedText` and
//     CATextLayer `string` (cap 128) and records the text layer's
//     frame as the text's origin/width inside its view; (iii)
//     builds the plain-string fallback with the name range BOLD,
//     as Facebook renders it; (iv) rejects a match whose measured
//     name is far wider than the view itself, or whose badge
//     would land off-screen horizontally; (v) dedupes window-wide,
//     not just host-plus-two-ancestors; (vi) never lets the
//     simulated layout wrap the name — a wrapped name's union
//     rect ends at the first line, not at the name's end.
//   * Root cause 9 — the badge is an OVERLAY, and the measurement was
//     already right (build #12, screenshots + log exported 14:49
//     08/12/26). Pixel-measured from the screenshots (screen 430pt
//     wide): top bar name 119pt on screen vs log nameW=121 font=17;
//     post header name 104pt vs log nameW=106 font=15; comment name
//     91pt vs log nameW=92 font=13; profile 170pt vs log nameW=170
//     font=24. Every surface matches its log within ~2pt. The parent
//     task's expectation for this round (post header font≈17 bold,
//     nameW≈118-125) was checked against the screenshots and is
//     WRONG: it mistakes the nav-title font (17pt) for the feed
//     header font (15pt semibold) and the comment font (13pt
//     semibold). Forcing font 17 would move the post-header badge
//     ~15pt RIGHT, onto "cập nhật", instead of fixing anything — so
//     the font source is NOT changed here. The real defect: the
//     badge is placed correctly at name-end + ~5pt, but it is drawn
//     ON TOP of the flowing text, so it covers the next ~15pt of it:
//     "đã" in the post header ("Phung The Anh đ[✓]cập nhật...") and
//     "· 1 n" in the comment ("Phung The Anh · [✓]gày · Tác giả").
//     The top bar and profile look right only because nothing follows
//     the name on those lines. No overlay x-offset can fix this: the
//     following word starts ~5pt after the name, and the badge is
//     20pt wide. Fixed: for "mixed" strings — a name followed by
//     more text on the same line — the badge is inserted INLINE as
//     an NSTextAttachment in the view's own attributed string, so
//     TextKit reflows the following text to the right of it, exactly
//     like Meta's real badge. The LEM experiment in the same 14:49
//     log already proved this works on these exact views (Dec 7
//     22:44): FBRichTextComponentView:mixed/330x40/get=1/set=1 and
//     exact/121x22/get=1/set=1, inline=2 overlay=0. Exact strings
//     (top bar, profile name) keep the overlay, which is already
//     correct there. The overlay remains the fallback whenever no
//     settable string is found, or the inline string would wrap a
//     single-line header (a comment header is one 19pt line in a
//     197pt view: widening the view first keeps it on one line
//     instead of clipping "Tác giả").
//   * Root cause 10 — the inline attachment is INVISIBLE. The insert
//     reserves the space (build #14 log exported 15:26 08/12/26:
//     "attach inline" for the post header AND the comment; screenshots
//     15:26-15:28 show "Phung The Anh [gap] đã cập nhật..." and
//     "Phung The Anh [gap] · 1 ngày · Tác giả" with the following text
//     pushed right but NO blue check in the gap, on BOTH surfaces).
//     Facebook's rich text views paint with CoreText (FBRichTextLayer
//     / CTFramesetter), which lays out the attachment run and reserves
//     its advance but never paints an NSTextAttachment image the way
//     UIKit TextKit does — the attachment's image is simply never
//     drawn. Fixed: the inline insert is kept as a SPACER (it is what
//     pushes the following text right), and the visible badge is
//     drawn as an overlay UIImageView exactly in its gap: right after
//     the name's end plus the non-breaking space the insert placed
//     there, on the name's own line. Same badge image, size and
//     window-wide dedupe as the plain overlay, so one occurrence
//     never shows two badges; the toggle-off cleanup sweep removes
//     this overlay too, because its host is no longer wanted by any
//     kept match. The attach log now says "inline+overlay" for this
//     route and "superview" for the plain overlay.
//   * Root cause 11 — the inline spacer is SHORTER than the badge.
//     Build #15 log (exported 15:55 08/12/26) proves the hybrid fires:
//     "attach inline+overlay ... badge=(110,0) size=20 nameW=106
//     font=15" for the post header and "badge=(95,0) ... nameW=92
//     font=13" for the comment. But the 15:55 screenshots show the
//     badge ON the following word: post header "Phung The Anh
//     [✓]đã cập nhật..." and comment "Phung The Anh [✓]1 ngày".
//     Pixel-measured on the 15:55 post-detail shot (1290px wide =
//     430pt): the name ends at 202.7pt on screen, the next word "đ"
//     starts at 226.3pt — only 23.6pt after the name end. The spacer
//     was meant to advance ~4pt (NBSP) + 20pt (attachment) + ~4pt
//     (the original space) = ~28pt, but it only advanced ~23.6pt:
//     the NSTextAttachment's real advance under CoreText is ~15pt,
//     not the 20pt its bounds claim (the fit check uses TextKit,
//     which measures the full 20pt, so it never noticed). The overlay
//     sits at name-end + ~4pt and is 20pt wide, so its right edge
//     lands on the first ~1pt of "đ" and visually touches it, and
//     the comment's "1" the same way. Fixed: the spacer is now ONLY
//     non-breaking spaces — glyphs CoreText and TextKit measure
//     identically — sized so its total advance is the badge width
//     plus 4pt on each side (~28pt for a 20pt badge), and the overlay
//     is centred in that advance, so the following word starts clear
//     of the badge. The attachment is dropped entirely (its advance
//     under CoreText is not trustworthy). A spacer left by an older
//     build is measured and upgraded to the new one on the next pass.
//     The attach log now also carries the spacer advance
//     ("spacer=...") so the next log proves the space reserved, not
//     just the badge point.
//   * Root cause 11b — a spacer without its badge. The same 15:55
//     screenshots show the profile-feed header with the gap but NO
//     badge, while the log proves "attach inline+overlay" fired for
//     that 286pt-wide occurrence twice. The spacer lives in the
//     string (it survives its badge being removed); the overlay is a
//     plain subview that the stale sweep can delete on a pass where
//     its host transiently is not wanted (cell re-layout / reuse),
//     leaving the bare gap behind. Fixed: the sweep now never removes
//     a badge whose host still has a direct child carrying the inline
//     spacer for the stored name — a spacer without a badge is the
//     broken state, so that badge is kept and repositioned on the
//     next pass instead of swept.
//   * Root cause 12 — badge too BIG and too LOW (build #17,
//     screenshots 18:19 08/12/26). Position is now correct on every
//     surface — one badge, right after the name, following text
//     clear of it — but the user reports the badge looks bigger
//     than Meta's real one and sits slightly low. Two causes:
//     (a) the size rule was fontSize x 1.2, clamped 20-24pt, so a
//     15pt post header wore a 20pt badge — taller than the name's
//     cap height, so it read as oversized next to the text. Meta's
//     real badge (see the user's "Hoàng Việt Hoàng" screenshots,
//     18:10 08/12/26: small check right after the name with a small
//     gap, on profile, posts and comments) is about 3/4 of the
//     letter height. (b) the badge was centred on the line
//     fragment's USED rect (ascender to descender), whose centre
//     sits below the cap height's centre — and the `badgeY < 0`
//     clamp then pushed it further down: for the comment the
//     badge's ideal top was ~-6pt in superview coordinates
//     (its view sits at y=-4), so the clamp to 0 left its centre
//     ~6pt below the cap centre, which is what read as "low".
//     Fixed: the badge side is now the name font size, clamped
//     15-20pt (15pt post, 15pt comment, 17pt top bar, 20pt
//     profile), and it is centred on the name's CAP HEIGHT
//     (baseline minus capHeight/2, from the name font at the name
//     range via locationForGlyphAtIndex), not on the line's used
//     rect; the `badgeY < 0` clamp is relaxed to -6pt so a
//     cap-centred badge whose top legitimately sits a few points
//     above its host's top is not pushed down. The inline spacer
//     is sized from the same size, so it shrinks with the badge
//     (~23pt for a 15pt badge) and the overlay stays centred in
//     it; the Settings self-test badge drops from 20pt to 16pt to
//     match the new feed size.
//   * Root cause 13 — the profile-feed header's overlay is suppressed
//     by a STALE badge (build #18, log exported 18:38 08/12/26).
//     The profile-feed header (330pt view) got "attach inline+overlay"
//     once at 18:33, then on a later pass only "attach inline" — with
//     no following overlay line — while the same post's 286pt
//     post-detail header re-logs "inline+overlay" on every pass, and
//     the screenshots show the feed header with the gap but no check.
//     In FBPAttachBadgeForMatch the only exits between the inline log
//     and the overlay attach are the off-screen return (impossible:
//     the badge point is ~x=119 on a 430pt screen, and it attached
//     fine at the same point one pass earlier) and the window-wide
//     same-line dedupe's silent return — so the dedupe found a badge
//     within 6pt of the target centre on ANOTHER host. That badge is
//     stale: when Facebook rebuilds a feed cell, the old badge survives
//     on its old superview (still mounted in the key window at the
//     same point — the dedupe search starts at the key window, so a
//     detached host could never be found) while the live header is a
//     new view on a new superview. The dedupe keys ONLY on the badge's
//     window point, so it cannot tell the stale badge from the live
//     one, and the live header keeps the gap but never gets its
//     overlay. Fixed: a well-placed existing badge only suppresses
//     the attach when it is LIVE — shown, its window rect on screen,
//     and its host still displaying this occurrence (a matching child
//     or the inline spacer). A stale badge is removed and the current
//     host gets its own. Same check in the UILabel fast path.
//   * Root cause 14 — post/comment badges take ~4-5s to appear
//     (user report 18:40 08/12/26). The triggers (cell layout,
//     didMoveToWindow, viewDidAppear) all fire when the screen
//     MOUNTS, but the header text arrives asynchronously — the model
//     sets the name after the cell mounts — so the first scan (0.3s
//     debounce + 0.75s throttle) finds nothing, and nothing
//     re-triggers until an incidental layout/scroll seconds later.
//     There was no hook on the text being set for non-UILabel views
//     (only the UILabel fast path had setText:/setAttributedText:).
//     Fixed: hook FBRichTextComponentView -setAttributedString: /
//     -setAttributedText: (and FBRichTextLayer -setAttributedString:
//     best-effort) to request a scan the moment the text lands; the
//     request is debounced and the scan throttled, so a burst of sets
//     costs one pass, and the worst case after the text arrives is
//     ~1s instead of ~4-5s.
//   * Root cause 15 — badge still a touch too big (user report
//     18:40 08/12/26: "tích nhỏ tí ngồi ngang vs tên"). Build #18
//     sizes were post/comment 15pt, top bar 17pt, profile 20pt.
//     Fixed: the size is now the name font size minus 2pt, clamped
//     13-19pt (post 13pt, comment 13pt, top bar 15pt, profile 19pt),
//     still centred on the name's cap height (root cause 12) so it
//     sits level with the name; the inline spacer auto-sizes from
//     the new size (badge + 4pt each side), so the gap stays clear.
//   * Root cause 16 — the profile main-name badge sits ~2pt too low
//     (user report 21:59 08/12/26: "cho dịch lên 1 tí giống cái
//     Phung The Anh trên đầu"). In the screenshot the top-bar badge
//     sits level with its name, but the profile badge's centre reads
//     below the cap height, hanging toward the baseline. The profile
//     is the only surface laid out as a centred paragraph in its
//     superview (Bloks/flexbox container, badge=(251,6) size=19 in
//     the build #18 log), so the cap-height centre is lifted by 2pt
//     ONLY on that centred-container path; post/comment and top-bar
//     badges keep their cap-height centre unchanged.
//   * Root cause 17 — the badge still pops in 1-3s after the page
//     opens (user report 22:00 08/12/26: "load trang mất tầm 1 3s
//     nó mới hiện", wants it level with the name and FIXED there
//     from the first frame). Build #20's scan-on-text-set cut the
//     old 4-5s delay, but the setter hook only REQUESTED a scan:
//     0.3s debounce + up to 0.75s throttle (+0.8s re-arm when
//     throttled) + a full window walk before the badge attached —
//     up to ~2s after the text landed, on top of the text itself
//     arriving asynchronously from Facebook's model. Fixed: the
//     rich-text setters now attach DIRECTLY to the view whose text
//     just landed (the fast-path pattern the UILabel hooks already
//     use), so the badge is there in the same runloop as the text;
//     the debounced scan stays as a backstop for views whose frame
//     was not final yet. The remaining delay is only Facebook's own
//     async text arrival, which no tweak can speed up: the badge
//     cannot appear before the name text exists.
//   * Root cause 18 — the fake follower count still does not show
//     (user report 10:15 09/12/26, build #30). The build #30 log
//     proves the prefs are read and the subtitle IS found —
//     "fakeFollowers seen BKBloksFlexboxView frame=(0,0,99,25)
//     src=accessibility" — but there is no "replaced" line: the
//     subtitle text lives ONLY in the accessibility label of a
//     Bloks view, and every rewrite path needs a settable string
//     (setText: / textStorage / setAttributedString:) that the
//     FoATextKitView/CoreText rendering does not expose. Fixed:
//     the subtitle half is covered with an opaque overlay label
//     showing the whole fake line (the whole line, not just the
//     number: a number-only patch would eat the following word
//     whenever the fake number is wider than the real one, e.g.
//     "199" over "1"). The overlay sits on the subtitle view's
//     superview at the view's own frame, in the subtitle's own
//     font/colour (resolved from a text layer or storage when
//     possible, else 15pt secondary text) on the nearest
//     non-clear background up the chain, and it is repositioned
//     on every scan pass and removed when the toggle goes off or
//     the counts empty, so the real number returns.
//   * Root cause 19 — root cause 13 is back: the profile-feed
//     header's overlay disappears again (user report 10:15
//     09/12/26, build #30: "Lai mat tich bai viet"). The build #30
//     log shows the 330pt header alternating "attach
//     inline+overlay" with lone "attach inline" (spacer installed,
//     no overlay), and the screenshot shows the gap with no check
//     while the top-bar badge renders fine. The only exits between
//     the inline log and the overlay attach are the off-screen
//     return (impossible: badge x=111 on a 430pt screen) and the
//     window-wide dedupe's silent return after refreshing a badge
//     on ANOTHER host. That badge can be live at that instant and
//     gone a moment later: the 330pt feed header and the 286pt
//     post-detail header are the same post rendered twice (both
//     badge=(111,2), nameW=106, font=15), so during navigation the
//     dedupe refreshes the detail's badge and the feed host gets
//     nothing — then the detail view is popped with its badge and
//     the feed header keeps a bare gap. Fixed: a successful refresh
//     on another host no longer returns — this host gets its own
//     badge too (the refresh puts the other badge exactly on the
//     target window point, and this host's badge lands on the same
//     point, so the two overlap exactly and the user sees one
//     check). FBPBadgeIsLiveForTarget is also hardened: the badge
//     must be in a window, with no hidden/transparent ancestor
//     and no clipping ancestor hiding it. The sweep now logs every
//     removal (class/frame, spacer flag) so a future disappearance
//     leaves a trace.
//   * Diagnostics: FBPTraceFire fires once per call site per launch, so
//     it cannot say which view got a badge. Attach and scan-summary
//     lines now go through FBPDiag (class + frame only, never the text).
//     Attach lines now also carry the measured name width, the font
//     size used and the layout width, so a wrong position can be
//     diagnosed from the next log without another screenshot.
//
// This version therefore works in three layers:
//   1. The UILabel hooks (fast path, now contains-match).
//   2. A window-level scan over the key window for ANY view whose
//      displayed string — text, attributedText, attributedString,
//      accessibilityLabel or accessibilityValue — CONTAINS the stored
//      name as a standalone name, attaching the badge to that view's
//      SUPERVIEW at the right edge of the name.
//   3. Triggers: UICollectionViewCell -layoutSubviews, UIView
//      -didMoveToWindow, UIViewController -viewDidAppear:, and the
//      rich-text setters (FBRichTextComponentView -setAttributedString: /
//      -setAttributedText:, FBRichTextLayer -setAttributedString: —
//      root cause 14: the text arrives after the cell mounts, so a
//      scan must also fire when the text lands), debounced ~0.3s and
//      throttled to one pass per 0.75s. Root cause 17: the setters
//      ALSO attach directly to the view whose text just landed, so
//      the badge appears in the same runloop as the text instead of
//      waiting for the debounced scan pass.
//
// Honest limitation: where the badge cannot go inline, it is an
// OVERLAY — drawn on top of the text, it does not push the following
// text aside the way a real inline badge does. Since root cause 9,
// "mixed" strings (a name followed by more text: post and comment
// headers) get the badge inline as a text attachment, so the
// following text reflows to its right; since root cause 10, that
// attachment is only a SPACER (CoreText never paints it), and the
// visible check is an overlay drawn in the spacer's gap; since root
// cause 11 the spacer is non-breaking spaces sized to the badge
// plus 4pt on each side, with the overlay centred in it, so the
// following text starts clear of the badge instead of under it.
// The overlay only covers the next word when no settable attributed
// string is found for that view, or when the inline string would wrap
// a single-line header that cannot be widened. An exact string (top
// bar, profile name) keeps the overlay, which is already correct
// there because nothing follows the name on the line. The position itself is computed from
// the name's glyph rect in the attributed string's own layout: exact
// for UILabels and for text views/layers that expose their
// attributed string (including CoreText fonts). For a container that
// exposes no string at all, the font is estimated from the view's
// height and the name range is assumed bold — the badge can then sit
// a few points off. The attach log lines carry the measured name
// width, font size, layout width and layer offset, so that case is
// visible in the log instead of silent. Inline attach lines are
// logged the same way (as "attach inline"), so the next log shows
// which route each surface took.

#import "FBPlus.h"
#import "FBPPrefs.h"
#import "FBPHeaders.h"
#import "FBPTrace.h"

#import <CoreText/CoreText.h>
#import <objc/runtime.h>

// Tag for the badge image view, found again with -viewWithTag: rather than
// re-created, so repeated scans cannot stack duplicate badges.
static const NSInteger kFBPVerifiedBadgeTag = 0xFB01;

// Tag for the fake-followers overlay label (build #31): a plain UILabel
// that covers a Bloks subtitle line whose text lives only in the
// accessibility label, showing the fake line. Distinct from the badge
// tag: the sweep, the badge dedupe and the scan's badge prune must
// never see it as a badge, and it must never be swept as one.
static const NSInteger kFBPFakeFollowersOverlayTag = 0xFB02;

// Forward declaration: the contains-match helper is defined with the
// window scan below, but the UILabel fast path above it needs it too.
static BOOL FBPNameRangeInString(NSString *candidate, NSString *target,
                                 NSRange *outRange);

// The key window lives with the scan below, but the window-wide dedupe
// above it needs it too.
static UIWindow *FBPVerifiedBadgeKeyWindow(void);

// The scan's display-text helper lives below too; the name-source
// resolver (used by both attach paths) needs it.
static NSString *FBPViewDisplayText(UIView *view);

// Defined with the scan / inline sections below; the dedupe-liveness
// check (used by both attach paths, root cause 13) needs them too.
static BOOL FBPViewMatchesName(UIView *view, NSString *target, NSRange *outRange,
                               NSString * _Nullable *outText);
static BOOL FBPHostHasInlineSpacer(UIView *host, NSString *target);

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

/// The badge colour word from Settings ("blue", "gold", "pink" or
/// "rainbow"); anything else (including an empty value) means blue.
static NSString *FBPVerifiedBadgeColorName(void) {
    NSString *color = [FBPPrefs.shared stringForKey:FBPKeyFakeVerifiedColor];
    color = [color stringByTrimmingCharactersInSet:
                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if ([color isEqualToString:@"gold"] || [color isEqualToString:@"pink"] ||
        [color isEqualToString:@"rainbow"]) return color;
    return @"blue";
}

/// The tint for a symbol badge: Facebook blue by default, gold
/// #F5B301, pink #FF5C8A. Rainbow is not a tint — its colours are
/// baked into the image itself (see FBPVerifiedBadgeImage).
static UIColor *FBPVerifiedBadgeTintColor(void) {
    NSString *color = FBPVerifiedBadgeColorName();
    if ([color isEqualToString:@"gold"]) {
        return [UIColor colorWithRed:245.0 / 255.0 green:179.0 / 255.0 blue:1.0 / 255.0 alpha:1.0];
    }
    if ([color isEqualToString:@"pink"]) {
        return [UIColor colorWithRed:255.0 / 255.0 green:92.0 / 255.0 blue:138.0 / 255.0 alpha:1.0];
    }
    return FBPVerifiedBadgeBlue();
}

/// The SF Symbol name to draw, trimmed; the default check when the
/// field is empty. An emoji in the field is not a symbol name — see
/// FBPVerifiedBadgeEmoji — and an unknown name still reaches
/// systemImageNamed:, which returns nil and the caller falls back
/// to the default check.
static NSString *FBPVerifiedBadgeIconName(void) {
    NSString *icon = [FBPPrefs.shared stringForKey:FBPKeyFakeVerifiedIcon];
    icon = [icon stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    return icon.length ? icon : @"checkmark.seal.fill";
}

/// The icon field when it holds a single emoji, else nil. A single
/// composed character sequence counts as an emoji when its first
/// scalar is not one of the ASCII letters, digits, "." and "-"
/// that SF Symbol names are made of — so "star.fill" and
/// "crown.fill" stay symbol names, while a crown, a star or a flag
/// is an emoji. A multi-cluster string (an emoji plus anything
/// else) is not a single emoji and falls through to the
/// symbol-name path.
static NSString *FBPVerifiedBadgeEmoji(void) {
    NSString *icon = [FBPPrefs.shared stringForKey:FBPKeyFakeVerifiedIcon];
    icon = [icon stringByTrimmingCharactersInSet:
                   [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!icon.length) return nil;
    __block NSUInteger clusters = 0;
    __block BOOL isEmoji = NO;
    [icon enumerateSubstringsInRange:NSMakeRange(0, icon.length)
                             options:NSStringEnumerationByComposedCharacterSequences
                          usingBlock:^(NSString *substring, NSRange substringRange,
                                       NSRange enclosingRange, BOOL *stop) {
        clusters++;
        if (clusters > 1) { *stop = YES; return; }
        unichar first = [substring characterAtIndex:0];
        if (!((first >= 'A' && first <= 'Z') || (first >= 'a' && first <= 'z') ||
              (first >= '0' && first <= '9') || first == '.' || first == '-')) {
            isEmoji = YES;
        }
    }];
    if (clusters != 1 || !isEmoji) return nil;
    return icon;
}

/// YES when the badge icon differs from the default check (an emoji
/// or another SF Symbol name is stored). Diagnostic only: the attach
/// log records it as a flag, never the icon text itself.
static BOOL FBPVerifiedBadgeIconIsCustom(void) {
    if ([FBPVerifiedBadgeEmoji() length] > 0) return YES;
    return ![FBPVerifiedBadgeIconName() isEqualToString:@"checkmark.seal.fill"];
}

/// The symbol image with a horizontal rainbow gradient baked in:
/// the symbol is first rendered as a black glyph (its alpha is the
/// shape), a rainbow gradient fills a second bitmap, and the glyph's
/// alpha cuts the gradient out (DestinationIn), so the check keeps
/// the symbol's shape in rainbow colours. SF Symbol images have no
/// CGImage of their own, so the glyph must go through drawInRect:
/// rather than a layer mask. The bitmap is cached per icon and size
/// so a scan pass does not re-render it.
static UIImage *FBPVerifiedBadgeRainbowImage(UIImage *symbol, CGFloat size) {
    static UIImage *cachedImage = nil;
    static CGFloat cachedSize = 0;
    static NSString *cachedIcon = nil;
    NSString *icon = FBPVerifiedBadgeIconName();
    if (cachedImage && cachedSize == size && [cachedIcon isEqualToString:icon]) return cachedImage;
    CGSize imageSize = CGSizeMake(size, size);
    UIGraphicsBeginImageContextWithOptions(imageSize, NO, 0);
    [symbol drawInRect:CGRectMake(0, 0, size, size)];
    UIImage *glyph = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!glyph) return symbol;
    UIGraphicsBeginImageContextWithOptions(imageSize, NO, 0);
    CGContextRef ctx = UIGraphicsGetCurrentContext();
    if (!ctx) { UIGraphicsEndImageContext(); return symbol; }
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    NSArray *colors = @[
        (id)[UIColor colorWithRed:1.0 green:0.23 blue:0.19 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:1.0 green:0.58 blue:0.0 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:1.0 green:0.85 blue:0.0 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.2 green:0.78 blue:0.35 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.0 green:0.48 blue:1.0 alpha:1.0].CGColor,
        (id)[UIColor colorWithRed:0.58 green:0.25 blue:1.0 alpha:1.0].CGColor,
    ];
    CGGradientRef gradient = CGGradientCreateWithColors(rgb, (CFArrayRef)colors, NULL);
    CGContextDrawLinearGradient(ctx, gradient, CGPointMake(0, size / 2.0), CGPointMake(size, size / 2.0), 0);
    CGGradientRelease(gradient);
    CGColorSpaceRelease(rgb);
    CGContextSetBlendMode(ctx, kCGBlendModeDestinationIn);
    [glyph drawInRect:CGRectMake(0, 0, size, size)];
    UIImage *rainbow = UIGraphicsGetImageFromCurrentImageContext();
    UIGraphicsEndImageContext();
    if (!rainbow) return symbol;
    cachedImage = rainbow;
    cachedSize = size;
    cachedIcon = [icon copy];
    return rainbow;
}

/// The badge image for the current Settings: the chosen SF Symbol,
/// or the default check when the name is unknown. "rainbow" bakes
/// the gradient into the image (so no tint is applied to it); every
/// other colour is a tint applied by the caller.
static UIImage *FBPVerifiedBadgeImage(CGFloat size) {
    NSString *icon = FBPVerifiedBadgeIconName();
    UIImage *symbol = [UIImage systemImageNamed:icon];
    if (!symbol) symbol = [UIImage systemImageNamed:@"checkmark.seal.fill"];
    if (!symbol) return nil;
    if ([FBPVerifiedBadgeColorName() isEqualToString:@"rainbow"]) {
        return FBPVerifiedBadgeRainbowImage(symbol, size);
    }
    return symbol;
}

// Badge side for a name rendered in `fontSize`: Meta's real badge
// is about 3/4 of the letter height, so the check should sit at
// the name's own scale, not tower over it — the old rule (~1.2x
// the font, clamped 20-24pt) made a 15pt post header wear a 20pt
// badge, taller than the name's cap height, and the user called
// it too big and too low (root cause 12). The size is now the font
// size minus 2pt, clamped 13-19pt (13pt post, 13pt comment, 15pt
// top bar, 19pt profile name) — a touch smaller still, per the
// user's 18:40 report (root cause 15). The Settings self-test badge
// uses 16pt, close to the feed size, so it still matches what the
// feed shows.
static CGFloat FBPVerifiedBadgeSizeForFontSize(CGFloat fontSize) {
    if (fontSize <= 0) fontSize = 17.0;
    CGFloat size = fontSize - 2.0;
    if (size < 13.0) size = 13.0;
    if (size > 19.0) size = 19.0;
    // User-tunable extra size (Settings > Appearance > "Cỡ tích"):
    // added AFTER the clamp, so +2 always means 2pt bigger than the
    // default 13/15/19pt and -2 always 2pt smaller. Clamped to
    // -4..+6 in Settings; the result is floored at 8pt so a -4 on a
    // 13pt post badge cannot shrink it to nothing. Every attach path
    // (label, inline, superview) sizes through this one function, so
    // the spacer advance follows the new size automatically.
    CGFloat offset = [FBPPrefs.shared doubleForKey:FBPKeyFakeVerifiedSizeOffset];
    if (offset < -4.0) offset = -4.0;
    if (offset > 6.0) offset = 6.0;
    size += offset;
    if (size < 8.0) size = 8.0;
    return size;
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
    // NOTE: `attributedText` is not visible on UILabel in the Theos
    // headers, so a direct `label.attributedText` access fails to
    // compile under -Werror (-Wobjc-method-access). Go through id,
    // guarded by respondsToSelector, as the rest of this file does.
    NSAttributedString *attr = nil;
    if ([label respondsToSelector:@selector(attributedText)]) {
        id v = [(id)label attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) attr = v;
    }
    NSString *attributed = attr.string;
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

/// Removes the badge attached directly TO `view`. Direct children
/// only: a recursive viewWithTag: would also find (and delete) a
/// fast-path badge on a label nested inside this view, which is a
/// different occurrence's badge.
static void FBPRemoveVerifiedBadgeFromView(UIView *view) {
    for (UIView *sub in view.subviews) {
        if (sub.tag == kFBPVerifiedBadgeTag) [sub removeFromSuperview];
    }
}

/// Creates the badge on `host` at `point` (host coordinates, the
/// badge's TOP-LEFT corner), sized `size` on a side, or repositions
/// the existing one and brings it to the front. Returns YES only
/// when a badge was newly created, so callers fire their trace
/// exactly once per badge. The badge is a label showing the emoji
/// when the icon setting holds a single emoji (at badge size, in
/// the emoji's own colours), otherwise an image view with the
/// chosen SF Symbol tinted by the chosen colour — or a rainbow
/// gradient image when that colour is picked. A badge left over
/// from the other mode is removed and recreated, so switching
/// between emoji and symbol never stacks two badges.
static BOOL FBPAttachBadgeAtPoint(UIView *host, CGPoint point, CGFloat size) {
    // The existing badge, if any, is a DIRECT child of this host. A
    // recursive viewWithTag: would find (and move) a badge belonging
    // to a label nested inside the host — a different occurrence.
    UIView *existing = nil;
    for (UIView *sub in host.subviews) {
        if (sub.tag == kFBPVerifiedBadgeTag) { existing = sub; break; }
    }

    NSString *emoji = FBPVerifiedBadgeEmoji();
    if (emoji) {
        UILabel *label = nil;
        if ([existing isKindOfClass:UILabel.class]) label = (UILabel *)existing;
        else if (existing) { [existing removeFromSuperview]; existing = nil; }
        if (label) {
            label.frame = CGRectMake(point.x, point.y, size, size);
            if (![label.text isEqualToString:emoji]) label.text = emoji;
            label.font = [UIFont systemFontOfSize:size];
            [host bringSubviewToFront:label];
            return NO;
        }
        label = [[UILabel alloc] initWithFrame:CGRectMake(point.x, point.y, size, size)];
        label.tag = kFBPVerifiedBadgeTag;
        label.text = emoji;
        label.font = [UIFont systemFontOfSize:size];
        label.textAlignment = NSTextAlignmentCenter;
        label.userInteractionEnabled = NO;
        label.accessibilityLabel = @"Fake verified badge (local only)";
        [host addSubview:label];
        [host bringSubviewToFront:label];
        return YES;
    }

    UIImage *image = FBPVerifiedBadgeImage(size);
    if (!image) return NO;
    UIImageView *badge = nil;
    if ([existing isKindOfClass:UIImageView.class]) badge = (UIImageView *)existing;
    else if (existing) { [existing removeFromSuperview]; existing = nil; }
    if (badge) {
        badge.frame = CGRectMake(point.x, point.y, size, size);
        badge.image = image;
        badge.tintColor = FBPVerifiedBadgeTintColor();
        [host bringSubviewToFront:badge];
        return NO;
    }

    badge = [[UIImageView alloc] initWithImage:image];
    badge.tag = kFBPVerifiedBadgeTag;
    badge.frame = CGRectMake(point.x, point.y, size, size);
    badge.contentMode = UIViewContentModeScaleAspectFit;
    badge.tintColor = FBPVerifiedBadgeTintColor();
    badge.userInteractionEnabled = NO;
    badge.accessibilityLabel = @"Fake verified badge (local only)";
    [host addSubview:badge];
    [host bringSubviewToFront:badge];
    return YES;
}

#pragma mark - Name geometry (TextKit)

/// The paragraph alignment of `attr` at `range`, or `fallback` when the
/// string carries no paragraph style there. Facebook's attributed
/// strings usually carry one; a plain string built from a font does not.
static NSTextAlignment FBPAlignmentInAttributedString(NSAttributedString *attr, NSRange range,
                                                      NSTextAlignment fallback) {
    if (!attr.length) return fallback;
    NSUInteger loc = MIN(range.location, attr.length - 1);
    NSParagraphStyle *style = [attr attribute:NSParagraphStyleAttributeName
                                      atIndex:loc
                               effectiveRange:NULL];
    return style ? style.alignment : fallback;
}

/// The ADVANCE width of the name substring of `attr` (its per-run
/// fonts), i.e. where the next character after the name starts. This
/// is the true right edge of the name: the glyphs' ink rect ends a
/// few points short of it (the last glyph's ink does not fill its
/// whole advance), which is what put the post-header badge ON the
/// end of "Anh". Measured with the same fonts the string renders
/// in, never a single font for the whole string.
static CGFloat FBPNameAdvanceWidth(NSAttributedString *attr, NSRange nameRange) {
    if (!attr.length || nameRange.location == NSNotFound ||
        NSMaxRange(nameRange) > attr.length) return 0;
    NSAttributedString *nameAttr = [attr attributedSubstringFromRange:nameRange];
    CGSize size = [nameAttr boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                          options:NSStringDrawingUsesLineFragmentOrigin
                                          context:nil].size;
    return ceil(size.width);
}

/// The font at `index` of `attr`, from NSFontAttributeName or from a
/// CoreText font (kCTFontAttributeName) — Facebook's rich-text strings
/// sometimes carry the font only as a CTFont, in which case an
/// NSFont-only lookup reports font=0 and the string measures at the
/// ~12pt default (build #11 log: top bar font=0, nameW=83 for a ~107pt
/// name). UIFont and CTFont are toll-free bridged, so a CTFont reads
/// as a UIFont. Returns nil when the string carries no font at all
/// at that index.
static UIFont *FBPFontAtIndex(NSAttributedString *attr, NSUInteger index) {
    if (!attr.length) return nil;
    NSUInteger loc = MIN(index, attr.length - 1);
    id fontValue = [attr attribute:NSFontAttributeName atIndex:loc effectiveRange:NULL];
    if ([fontValue isKindOfClass:UIFont.class]) return (UIFont *)fontValue;
    // A CTFont stored under NSFontAttributeName, or any other font
    // object: toll-free bridged, it reads as a UIFont. Only plain
    // strings/numbers (never a font) are excluded.
    if (fontValue && ![fontValue isKindOfClass:NSString.class] &&
        ![fontValue isKindOfClass:NSNumber.class]) {
        return (UIFont *)fontValue;
    }
    id ctFont = [attr attribute:(__bridge NSString *)kCTFontAttributeName
                        atIndex:loc
                 effectiveRange:NULL];
    if (ctFont && ![ctFont isKindOfClass:NSString.class] &&
        ![ctFont isKindOfClass:NSNumber.class]) {
        return (UIFont *)ctFont;
    }
    return nil;
}

/// Best-effort font for a view when no attributed string yields one:
/// the view's own `font` property, else a size estimated from a
/// single-line-looking view's height, else 17pt system. Used to
/// normalise a font-less attributed string (below) and as the last
/// resort for a plain string. Never a substitute for the attributed
/// string's own per-run fonts — the layer/descendant lookups are what
/// find the real font.
static UIFont *FBPBestGuessFontForView(UIView *view) {
    if ([view respondsToSelector:@selector(font)]) {
        // `font` on a bare id resolves to a CoreFoundation accessor
        // returning CFTypeRef, so cast to UIFont* first (same note as
        // the old step-(d) code this was extracted from).
        UIFont *v = (UIFont *)[(id)view font];
        if ([v isKindOfClass:UIFont.class]) return v;
    }
    CGFloat h = CGRectGetHeight(view.bounds);
    if (h >= 16 && h <= 34) {
        return [UIFont systemFontOfSize:MAX(13.0, MIN(30.0, h / 1.15))];
    }
    return [UIFont systemFontOfSize:17];
}

/// Returns `attr` unchanged when its name range already carries a
/// usable font, otherwise a copy with `fallbackFont` set on the name
/// range. Measuring a font-less string uses the ~12pt default, which
/// is what put the top-bar badge ~24pt short — so the string is
/// normalised BEFORE any measurement, never after.
static NSAttributedString *FBPAttributedStringByEnsuringFontForNameRange(NSAttributedString *attr,
                                                                          NSRange nameRange,
                                                                          UIFont *fallbackFont) {
    if (!attr.length || nameRange.location == NSNotFound) return attr;
    if (FBPFontAtIndex(attr, nameRange.location)) return attr;
    if (!fallbackFont) return attr;
    NSMutableAttributedString *mutableAttr = [attr mutableCopy];
    [mutableAttr addAttribute:NSFontAttributeName value:fallbackFont range:nameRange];
    return mutableAttr;
}

/// Lays `attr` out in a container `layoutWidth` wide with `alignment`
/// and returns, through the out-parameters, the x of the name's first
/// glyph, the x just past its last glyph, and the vertical centre of
/// the line the name sits on (all in container coordinates). TextKit
/// honours the string's per-run fonts, so a bold name in regular body
/// text — or a 24pt profile name whose first run is 17pt — measures
/// exactly. The old code measured the whole string with the font at
/// index 0 and centred the badge on the whole view: that is what put
/// it 80pt too far right on post headers, on the URL line of
/// comments, and 48pt short (on top of "Anh") on the profile name.
/// Returns NO when the range is unusable or the container is too narrow.
static BOOL FBPNameGeometryInAttributedString(NSAttributedString *attr, NSRange nameRange,
                                              CGFloat layoutWidth, NSTextAlignment alignment,
                                              CGFloat *outStartX, CGFloat *outEndX,
                                              CGFloat *outLineMidY, CGFloat *outCapMidY) {
    if (!attr.length || nameRange.location == NSNotFound ||
        NSMaxRange(nameRange) > attr.length || layoutWidth < 20) return NO;
    NSMutableAttributedString *mutableAttr = [attr mutableCopy];
    NSRange fullRange = NSMakeRange(0, mutableAttr.length);
    NSMutableParagraphStyle *style = [[NSMutableParagraphStyle alloc] init];
    NSParagraphStyle *existing = [mutableAttr attribute:NSParagraphStyleAttributeName
                                            atIndex:MIN(nameRange.location, mutableAttr.length - 1)
                                     effectiveRange:NULL];
    if (existing) style = [existing mutableCopy];
    style.alignment = alignment;
    [mutableAttr addAttribute:NSParagraphStyleAttributeName value:style range:fullRange];
    NSTextStorage *storage = [[NSTextStorage alloc] initWithAttributedString:mutableAttr];
    NSLayoutManager *manager = [[NSLayoutManager alloc] init];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:CGSizeMake(layoutWidth, CGFLOAT_MAX)];
    container.lineFragmentPadding = 0;
    [manager addTextContainer:container];
    [storage addLayoutManager:manager];
    [manager ensureLayoutForTextContainer:container];
    NSRange glyphRange = [manager glyphRangeForCharacterRange:nameRange actualCharacterRange:NULL];
    if (!glyphRange.length) return NO;
    // Cap-height centre (root cause 12): the baseline of the name's
    // first glyph minus half its cap height. locationForGlyphAtIndex
    // returns the glyph's baseline origin, in container coordinates
    // — the same frame as lineMidY, so callers use it the same way.
    // Meta's badge is centred on the cap height, not on the whole
    // line: the used rect's midY (ascender to descender) sits below
    // the cap centre, which is what made the badge read as "low".
    if (outCapMidY) {
        UIFont *capFont = FBPFontAtIndex(attr, nameRange.location)
            ?: [UIFont systemFontOfSize:17];
        CGPoint glyphLoc = [manager locationForGlyphAtIndex:glyphRange.location];
        *outCapMidY = glyphLoc.y - capFont.capHeight / 2.0;
    }
    CGRect glyphRect = [manager boundingRectForGlyphRange:glyphRange inTextContainer:container];
    // If the name's glyphs span more than one line fragment, the
    // simulated layout WRAPPED the name (the container is narrower
    // than the name) — the union rect's right edge is then the FIRST
    // line's end, not the name's end. A real single-line title
    // truncates rather than wraps, so fall back to the name's own
    // advance width placed by the paragraph alignment, on the first
    // line's centre.
    CGRect firstFrag = [manager lineFragmentRectForGlyphAtIndex:glyphRange.location effectiveRange:NULL];
    CGRect lastFrag = [manager lineFragmentRectForGlyphAtIndex:NSMaxRange(glyphRange) - 1 effectiveRange:NULL];
    if (fabs(CGRectGetMinY(firstFrag) - CGRectGetMinY(lastFrag)) > 0.5) {
        CGFloat wrappedNameW = FBPNameAdvanceWidth(attr, nameRange);
        CGFloat wrappedStartX = 0;
        if (alignment == NSTextAlignmentCenter) wrappedStartX = (layoutWidth - wrappedNameW) / 2.0;
        else if (alignment == NSTextAlignmentRight) wrappedStartX = layoutWidth - wrappedNameW;
        if (wrappedStartX < 0) wrappedStartX = 0;
        if (outStartX) *outStartX = wrappedStartX;
        if (outEndX) *outEndX = wrappedStartX + wrappedNameW;
        if (outLineMidY) {
            CGRect usedRect = [manager lineFragmentUsedRectForGlyphAtIndex:glyphRange.location
                                                            effectiveRange:NULL];
            *outLineMidY = CGRectGetMidY(usedRect);
        }
        return YES;
    }
    // The x just past the name's advance: the next glyph's origin when
    // it starts on the same line fragment, else the ink rect's right edge.
    // Either can fall short of the true advance end (ink does not fill
    // the last glyph's advance; the next glyph may be a space whose
    // location is the advance end, or may not exist), so take the max
    // with the name's measured advance width from its first glyph's x.
    // The max can overshoot by at most a following space (~4pt), which
    // still reads as "just after the name" — the shortfall is what
    // overlapped "Anh" and must never happen.
    CGFloat endX = CGRectGetMaxX(glyphRect);
    NSUInteger nextGlyph = NSMaxRange(glyphRange);
    if (nextGlyph < manager.numberOfGlyphs) {
        CGRect frag1 = [manager lineFragmentRectForGlyphAtIndex:glyphRange.location effectiveRange:NULL];
        CGRect frag2 = [manager lineFragmentRectForGlyphAtIndex:nextGlyph effectiveRange:NULL];
        if (fabs(CGRectGetMinY(frag1) - CGRectGetMinY(frag2)) < 0.5) {
            endX = [manager locationForGlyphAtIndex:nextGlyph].x;
        }
    }
    CGFloat advanceEndX = CGRectGetMinX(glyphRect) + FBPNameAdvanceWidth(attr, nameRange);
    if (advanceEndX > endX) endX = advanceEndX;
    if (outStartX) *outStartX = CGRectGetMinX(glyphRect);
    if (outEndX) *outEndX = endX;
    // The line's centre comes from the line fragment's USED rect, not
    // the glyphs' ink rect: the ink rect's midY is the middle of the
    // name's ink, which skews when the line's glyphs have uneven
    // ink bounds, and the old code's whole-view centring is what
    // dropped the comment badge onto the URL line. The used rect is
    // the line the name actually sits on, in container coordinates.
    if (outLineMidY) {
        CGRect usedRect = [manager lineFragmentUsedRectForGlyphAtIndex:glyphRange.location
                                                        effectiveRange:NULL];
        *outLineMidY = CGRectGetMidY(usedRect);
    }
    return YES;
}

/// A badge already on the same text line as `windowPoint` (no more than
/// 12pt away vertically, 120pt horizontally) inside `root`'s subtree,
/// excluding badges that are direct children of `host` (the host's own
/// badge is repositioned, not a duplicate). The same header is rendered
/// by two parallel text views, so the fast path and the scan can each
/// badge it once; the old per-view tag check could not see the other
/// view's badge, and the header got two badges ~80pt apart. The
/// same-line box is what keeps this from suppressing a different
/// occurrence: two comments' badges are ~70pt apart vertically, two
/// posts' even further, so they never match.
static UIView *FBPBadgeOnSameLine(UIView *root, CGPoint windowPoint, UIView *host) {
    if (!root) return nil;
    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:root];
    NSInteger visited = 0;
    while (stack.count && visited < 4000) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        visited++;
        if (view.tag == kFBPVerifiedBadgeTag) {
            if (view.superview == host) continue;
            // The Settings self-test badge is not a feed badge: it must
            // never count as the duplicate of a post/comment badge (and
            // vice versa).
            if (FBPViewIsInOwnSettings(view)) continue;
            CGPoint centre = [view convertPoint:CGPointMake(CGRectGetMidX(view.bounds),
                                                            CGRectGetMidY(view.bounds))
                                            toView:nil];
            if (fabs(centre.y - windowPoint.y) <= 12.0 &&
                fabs(centre.x - windowPoint.x) <= 120.0) return view;
            continue;
        }
        for (UIView *sub in view.subviews) [stack addObject:sub];
    }
    return nil;
}

/// The badge for this name occurrence, if one already exists on the
/// same line ANYWHERE in the key window. The old search (host plus
/// two ancestors) could not see a badge in a different subtree: the
/// comment's two badges live in parallel subtrees — a ComponentKit
/// text view and a touch-state wrapper around the same comment —
/// whose common ancestor is the cell, three levels up, so the
/// comment got two badges (build #11 screenshots). A window-wide
/// search is one traversal per attach (a few attaches per pass), and
/// the same-line box keeps it from suppressing a different
/// occurrence. Falls back to the host's subtree when there is no key
/// window yet (early launch).
static UIView *FBPExistingBadgeForOccurrence(UIView *host, CGPoint pointInHost) {
    CGPoint windowPoint = [host convertPoint:pointInHost toView:nil];
    UIWindow *window = FBPVerifiedBadgeKeyWindow();
    if (window) return FBPBadgeOnSameLine(window, windowPoint, host);
    UIView *found = FBPBadgeOnSameLine(host, windowPoint, host);
    if (found) return found;
    UIView *ancestor = host.superview;
    for (int level = 0; level < 2 && ancestor; level++) {
        found = FBPBadgeOnSameLine(ancestor, windowPoint, host);
        if (found) return found;
        ancestor = ancestor.superview;
    }
    return nil;
}

/// YES when `badge` is the live, visible badge for `target` — not a
/// stale one left on a host whose text is gone. The window-wide
/// same-line dedupe keys only on the badge's window point, so when
/// Facebook rebuilds a feed cell the old badge can survive on its old
/// superview (still mounted in the key window at the same point)
/// while the live header is a new view on a new superview: the dedupe
/// then finds the stale badge and silently suppresses the live one,
/// leaving the gap with no check (root cause 13). A badge is live
/// only when it is shown, its window rect is on screen, and its host
/// still displays this occurrence — a direct child matching the name,
/// or the inline spacer. A genuinely duplicated live rendering (two
/// parallel views at the same point, both still matching) still
/// counts as live, so it still suppresses correctly and the header
/// never shows two badges.
static BOOL FBPBadgeIsLiveForTarget(UIView *badge, NSString *target) {
    if (!badge || !target) return NO;
    if (badge.hidden || badge.alpha <= 0.01) return NO;
    UIView *host = badge.superview;
    if (!host || host.hidden || host.alpha <= 0.01) return NO;
    // Build #31: the badge must actually be IN a window. A badge on a
    // host that was removed from the window (a popped screen, a cell
    // in the reuse pool) can still pass every check below — its
    // convertRect still lands inside the window bounds — and then
    // suppress the live occurrence's own badge.
    UIWindow *window = badge.window ?: FBPVerifiedBadgeKeyWindow();
    if (!window) return NO;
    CGRect frameInWindow = [badge convertRect:badge.bounds toView:window];
    if (!CGRectIntersectsRect(frameInWindow, window.bounds)) return NO;
    // No hidden / transparent ancestor, and no clipping ancestor
    // hiding it: a badge scrolled out of its scroll view, or outside
    // a clipsToBounds container, still has a window rect that
    // intersects the window (convertRect does not account for
    // ancestor clipping), so the window check above cannot see it.
    for (UIView *ancestor = host; ancestor && ancestor != window; ancestor = ancestor.superview) {
        if (ancestor.hidden || ancestor.alpha <= 0.01) return NO;
        if (ancestor.clipsToBounds) {
            CGRect frameInAncestor = [badge convertRect:badge.bounds toView:ancestor];
            if (!CGRectIntersectsRect(frameInAncestor, ancestor.bounds)) return NO;
        }
    }
    for (UIView *child in host.subviews) {
        if (child.tag == kFBPVerifiedBadgeTag) continue;
        NSRange range;
        NSString *text = nil;
        if (FBPViewMatchesName(child, target, &range, &text)) return YES;
    }
    if (FBPHostHasInlineSpacer(host, target)) return YES;
    return NO;
}

/// Repositions an existing badge to `pointInHost` and restyles it to
/// the current Settings (colour/icon/size). The dedupe search finds
/// badges in a parallel subtree, not on `host` itself, so the attach
/// helper (which only refreshes direct children of its host) cannot
/// do this — without it, a colour/icon change, or a lift inside the
/// 6pt well-placed window, never reached a badge already on screen
/// (build #28: colour set to gold, badge stayed blue). Returns YES
/// when the badge was refreshed in place; NO when it is the wrong
/// kind for the current icon (emoji label vs symbol image) and the
/// caller should drop it and attach fresh instead.
static BOOL FBPRefreshBadgeInPlace(UIView *existing, UIView *host, CGPoint pointInHost, CGFloat size) {
    if (!existing || !existing.superview || !host) return NO;
    CGPoint p = [host convertPoint:pointInHost toView:existing.superview];
    NSString *emoji = FBPVerifiedBadgeEmoji();
    if (emoji) {
        if (![existing isKindOfClass:UILabel.class]) return NO;
        UILabel *label = (UILabel *)existing;
        label.frame = CGRectMake(p.x, p.y, size, size);
        if (![label.text isEqualToString:emoji]) label.text = emoji;
        label.font = [UIFont systemFontOfSize:size];
        [existing.superview bringSubviewToFront:existing];
        return YES;
    }
    if (![existing isKindOfClass:UIImageView.class]) return NO;
    UIImage *image = FBPVerifiedBadgeImage(size);
    if (!image) return NO;
    UIImageView *badge = (UIImageView *)existing;
    badge.frame = CGRectMake(p.x, p.y, size, size);
    badge.image = image;
    badge.tintColor = FBPVerifiedBadgeTintColor();
    [existing.superview bringSubviewToFront:existing];
    return YES;
}

/// Attaches (or repositions) the badge on a UILabel at `point` (label
/// coordinates), with the same-line dedupe: if a badge for this
/// occurrence already exists at (approximately) the right place, leave
/// it; if it exists but is misplaced, drop it and attach the correct
/// one — so the result no longer depends on whether the fast path or
/// the scan ran first.
static void FBPAttachLabelBadge(UILabel *label, CGPoint point, CGFloat nameWidth, CGFloat fontSize) {
    CGFloat size = FBPVerifiedBadgeSizeForFontSize(fontSize);
    UIView *existing = FBPExistingBadgeForOccurrence(label, point);
    if (existing) {
        CGPoint centre = [existing convertPoint:CGPointMake(CGRectGetMidX(existing.bounds),
                                                            CGRectGetMidY(existing.bounds))
                                                toView:nil];
        // Compare CENTRES, not a centre with the badge's top-left
        // point: the old code compared the existing badge's centre
        // against `point` (top-left), which is always ~size/2 away,
        // so it almost never matched and the badge was torn down
        // and re-attached on every pass instead of being left alone.
        CGPoint targetCentre = [label convertPoint:CGPointMake(point.x + size / 2.0,
                                                               point.y + size / 2.0)
                                           toView:nil];
        BOOL wellPlaced = (fabs(centre.x - targetCentre.x) <= 6.0 &&
                          fabs(centre.y - targetCentre.y) <= 6.0);
        // Root cause 13: a well-placed badge only suppresses this
        // attach when it is live. A stale badge on a rebuilt cell's
        // old host is dropped so this label gets its own badge.
        // Build #31: a successful refresh on ANOTHER host (the dedupe
        // search excludes this label's own badges, so `existing` is
        // always elsewhere) no longer returns. The refreshed badge
        // still belongs to the other host, which can disappear at any
        // moment (navigation pop, cell reuse), leaving this label
        // bare — the same bare-gap failure as the superview path.
        // Fall through and attach on this label too: the refresh puts
        // the other badge exactly on the target window point, and
        // this label's badge lands on the same point, so the two
        // overlap exactly and the user sees one check.
        BOOL refreshedElsewhere = NO;
        if (wellPlaced) {
            NSString *liveTarget = FBPVerifiedBadgeTargetName();
            if (liveTarget && FBPBadgeIsLiveForTarget(existing, liveTarget)) {
                // Live-update, same as the superview path below: a
                // colour/icon change must reach a badge already on
                // screen instead of freezing the old one.
                refreshedElsewhere = FBPRefreshBadgeInPlace(existing, label, point, size);
            }
        }
        if (!refreshedElsewhere) [existing removeFromSuperview];
    }
    if (FBPAttachBadgeAtPoint(label, point, size)) {
        FBPTraceFire("verifiedBadge.attached");
        FBPDiag(@"verifiedBadge", @"attach label %@ frame=(%.0f,%.0f,%.0f,%.0f) badge=(%.0f,%.0f) size=%.0f nameW=%.0f font=%.0f color=%@",
                NSStringFromClass([label class]),
                CGRectGetMinX(label.frame), CGRectGetMinY(label.frame),
                CGRectGetWidth(label.frame), CGRectGetHeight(label.frame),
                point.x, point.y, size, nameWidth, fontSize, FBPVerifiedBadgeColorName());
    }
}

#pragma mark - Fake follower / following counts (local only)

/// The number run immediately before the first occurrence of
/// `marker` in `string`, or NSNotFound when there is no number
/// there. Walks backwards from the marker over spaces, then over
/// digits, "." and ",". A space between two digit runs counts as a
/// thousands separator, so "10 234" replaces as one number instead
/// of leaving a stray "10 " behind.
static NSRange FBPNumberRangeBeforeMarker(NSString *string, NSString *marker) {
    NSRange markerRange = [string rangeOfString:marker options:NSCaseInsensitiveSearch];
    if (markerRange.location == NSNotFound) return NSMakeRange(NSNotFound, 0);
    NSUInteger end = markerRange.location;
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    while (end > 0 && [spaces characterIsMember:[string characterAtIndex:end - 1]]) end--;
    NSCharacterSet *numberChars = [NSCharacterSet characterSetWithCharactersInString:@"0123456789.,"];
    NSUInteger start = end;
    while (start > 0) {
        unichar c = [string characterAtIndex:start - 1];
        if ([numberChars characterIsMember:c]) { start--; continue; }
        if ([spaces characterIsMember:c] && start > 1 &&
            [numberChars characterIsMember:[string characterAtIndex:start - 2]]) { start--; continue; }
        break;
    }
    if (start == end) return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(start, end - start);
}

/// The edits that turn a followers line into the user's custom
/// counts. Each edit is @[ NSValue(range in `text`), replacement ].
/// Edits are ordered rightmost-first, so applying them in order to a
/// mutable copy of `text` yields the rewritten string. Returns nil
/// when the text holds no followers line or nothing would change.
/// A followers line can share its text view with other header lines
/// (name above, bio below), so the match is per line: a line
/// qualifies when it is short (< 80 chars), starts with a digit and
/// carries a followers marker ("người theo dõi" / "followers" or
/// "đang theo dõi" / "Following"). The old whole-string check
/// rejected those views outright — the toggle was on and the count
/// was set, yet the profile kept its real numbers and the log had
/// no follower lines at all (build #28). Post/comment body text
/// never matches a qualifying line, so it is never rewritten. A
/// stored count that is empty leaves that number alone.
static NSArray<NSArray *> * _Nullable FBPFakeFollowersEdits(NSString *text) {
    if (!FBPEnabled(FBPKeyFakeFollowers)) return nil;
    if (!text.length) return nil;
    NSString *followerCount = [FBPPrefs.shared stringForKey:FBPKeyFakeFollowerCount];
    followerCount = [followerCount stringByTrimmingCharactersInSet:
                                    [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSString *followingCount = [FBPPrefs.shared stringForKey:FBPKeyFakeFollowingCount];
    followingCount = [followingCount stringByTrimmingCharactersInSet:
                                     [NSCharacterSet whitespaceAndNewlineCharacterSet]];
    if (!followerCount.length && !followingCount.length) return nil;
    NSMutableArray<NSArray *> *edits = [NSMutableArray array];
    NSUInteger length = text.length;
    NSUInteger lineStart = 0;
    while (lineStart < length) {
        NSRange lineRange = [text lineRangeForRange:NSMakeRange(lineStart, 0)];
        if (lineRange.length == 0) break;
        NSString *line = [text substringWithRange:lineRange];
        NSString *trimmedLine = [line stringByTrimmingCharactersInSet:
                                        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmedLine.length && trimmedLine.length < 80 &&
            [[NSCharacterSet decimalDigitCharacterSet]
                characterIsMember:[trimmedLine characterAtIndex:0]]) {
            // Offset of the trimmed line inside the full string, so
            // ranges computed on the line apply to the original too.
            NSRange firstVisible = [line rangeOfCharacterFromSet:
                [NSCharacterSet whitespaceAndNewlineCharacterSet].invertedSet];
            NSUInteger offset = lineRange.location +
                (firstVisible.location == NSNotFound ? 0 : firstVisible.location);
            NSRange followingRange = FBPNumberRangeBeforeMarker(trimmedLine, @"đang theo dõi");
            if (followingRange.location == NSNotFound) {
                followingRange = FBPNumberRangeBeforeMarker(trimmedLine, @"Following");
            }
            if (followingRange.location != NSNotFound && followingCount.length) {
                [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(followingRange.location + offset, followingRange.length)],
                                    followingCount ]];
            }
            NSRange followersRange = FBPNumberRangeBeforeMarker(trimmedLine, @"người theo dõi");
            if (followersRange.location == NSNotFound) {
                followersRange = FBPNumberRangeBeforeMarker(trimmedLine, @"followers");
            }
            if (followersRange.location != NSNotFound && followerCount.length) {
                [edits addObject:@[ [NSValue valueWithRange:NSMakeRange(followersRange.location + offset, followersRange.length)],
                                    followerCount ]];
            }
        }
        lineStart = NSMaxRange(lineRange);
    }
    if (!edits.count) return nil;
    // Rightmost first, so applying one edit cannot shift the next
    // edit's range. (The following number sits after the followers
    // number in the line, so it is already rightmost in practice;
    // the sort is what guarantees it.)
    [edits sortUsingComparator:^NSComparisonResult(NSArray *a, NSArray *b) {
        NSRange ra = [a[0] rangeValue], rb = [b[0] rangeValue];
        if (ra.location > rb.location) return NSOrderedAscending;
        if (ra.location < rb.location) return NSOrderedDescending;
        return NSOrderedSame;
    }];
    return edits;
}

/// Applies `edits` (rightmost-first, from FBPFakeFollowersEdits)
/// to a copy of `text`. Returns the rewritten string, or nil when
/// the edits change nothing.
static NSString * _Nullable FBPStringByApplyingFakeFollowersEdits(NSString *text, NSArray<NSArray *> *edits) {
    NSMutableString *replaced = [text mutableCopy];
    for (NSArray *edit in edits) {
        [replaced replaceCharactersInRange:[edit[0] rangeValue] withString:edit[1]];
    }
    if ([replaced isEqualToString:text]) return nil;
    return [replaced copy];
}

/// YES when any line of `text` looks like a followers line (short,
/// starts with a digit, carries a followers marker) — whether or
/// not an edit applies. Diagnostic only: it tells the log the
/// subtitle was reached even when the toggle is off, the counts are
/// empty, or the numbers already match.
static BOOL FBPTextHasFollowersLine(NSString *text) {
    if (!text.length) return NO;
    NSUInteger length = text.length;
    NSUInteger lineStart = 0;
    while (lineStart < length) {
        NSRange lineRange = [text lineRangeForRange:NSMakeRange(lineStart, 0)];
        if (lineRange.length == 0) break;
        NSString *trimmedLine = [[text substringWithRange:lineRange] stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (trimmedLine.length && trimmedLine.length < 80 &&
            [[NSCharacterSet decimalDigitCharacterSet]
                characterIsMember:[trimmedLine characterAtIndex:0]] &&
            ([trimmedLine rangeOfString:@"người theo dõi" options:NSCaseInsensitiveSearch].location != NSNotFound ||
             [trimmedLine rangeOfString:@"followers" options:NSCaseInsensitiveSearch].location != NSNotFound ||
             [trimmedLine rangeOfString:@"đang theo dõi" options:NSCaseInsensitiveSearch].location != NSNotFound ||
             [trimmedLine rangeOfString:@"Following" options:NSCaseInsensitiveSearch].location != NSNotFound)) {
            return YES;
        }
        lineStart = NSMaxRange(lineRange);
    }
    return NO;
}

/// Logs the first followers line seen without a replacement in this
/// launch (class/frame only, never text): it proves the subtitle was
/// reached, and the flags say why nothing changed — toggle off, or
/// no counts entered. Without it, a silent function and a missing
/// subtitle look identical in the log (build #28). `source` says
/// where the line was seen from (label / rich / rich-direct / plain
/// / text / accessibility), so build #30 can tell a found-but-
/// unwritable subtitle from a subtitle that was never reached.
static void FBPLogFakeFollowersSeenOnce(UIView *view, NSString *source) {
    static BOOL logged = NO;
    if (logged || !view) return;
    logged = YES;
    BOOL toggleOn = FBPEnabled(FBPKeyFakeFollowers);
    NSString *followerCount = [FBPPrefs.shared stringForKey:FBPKeyFakeFollowerCount];
    NSString *followingCount = [FBPPrefs.shared stringForKey:FBPKeyFakeFollowingCount];
    FBPDiag(@"fakeFollowers", @"seen %@ frame=(%.0f,%.0f,%.0f,%.0f) toggle=%d hasFollowers=%d hasFollowing=%d src=%@",
            NSStringFromClass([view class]),
            CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
            CGRectGetWidth(view.frame), CGRectGetHeight(view.frame),
            toggleOn ? 1 : 0,
            (followerCount.length > 0) ? 1 : 0,
            (followingCount.length > 0) ? 1 : 0,
            source ?: @"?");
}

/// Rewrites a UILabel's followers line with the custom counts, if
/// it is one. Runs on every label the fast path and the scan visit,
/// so it must be cheap for the 99% of labels that are not the
/// subtitle: the toggle, the length and the first-character checks
/// reject those before any string is allocated. Writes back only
/// when the text actually changed, so setting the text cannot
/// re-enter this helper in a loop (the rewritten text rewrites to
/// itself); the static guard below is what keeps a layout-triggered
/// storm from stacking writes anyway. Attributed labels keep their
/// attributes: the same edits are applied to a mutable copy of the
/// attributed string instead of rebuilding it from scratch. The
/// real numbers come back as soon as Facebook rebuilds the header
/// — the rewrite only lives in the on-screen string — so turning
/// the toggle off and reopening the profile restores them.
static void FBPApplyFakeFollowersToLabel(UILabel *label) {
    static BOOL applying = NO;
    if (applying) return;
    // Our own overlay label is already fake: never rewrite it (its
    // text would consume the once-per-launch "seen" log, and its
    // setText: would re-enter this helper on every placement).
    if (label.tag == kFBPFakeFollowersOverlayTag) return;
    if (FBPViewIsInOwnSettings(label) || FBPViewIsInAlert(label)) return;
    NSString *text = FBPVerifiedBadgeLabelText(label);
    if (!text.length) return;
    NSArray<NSArray *> *edits = FBPFakeFollowersEdits(text);
    if (!edits) {
        if (FBPTextHasFollowersLine(text)) FBPLogFakeFollowersSeenOnce(label, @"label");
        return;
    }
    NSString *replaced = FBPStringByApplyingFakeFollowersEdits(text, edits);
    if (!replaced) return;
    // Same -Werror note as FBPVerifiedBadgeLabelText: the label's
    // attributed string must be read and written through id, never
    // as a direct `label.attributedText` access on the typed receiver.
    NSAttributedString *labelAttr = nil;
    if ([label respondsToSelector:@selector(attributedText)]) {
        id v = [(id)label attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) labelAttr = v;
    }
    applying = YES;
    if (labelAttr.length && [labelAttr.string isEqualToString:text]) {
        NSMutableAttributedString *workingAttr = [labelAttr mutableCopy];
        for (NSArray *edit in edits) {
            [workingAttr replaceCharactersInRange:[edit[0] rangeValue] withString:edit[1]];
        }
        [(id)label setAttributedText:workingAttr];
    } else {
        label.text = replaced;
    }
    applying = NO;
    FBPDiag(@"fakeFollowers", @"replaced label %@ frame=(%.0f,%.0f,%.0f,%.0f)",
            NSStringFromClass([label class]),
            CGRectGetMinX(label.frame), CGRectGetMinY(label.frame),
            CGRectGetWidth(label.frame), CGRectGetHeight(label.frame));
}

// FBPApplyFakeFollowersToRichText is defined after the inline-holder
// machinery below (it resolves the settable string through
// FBPFindInlineHolder, which is defined there). Its callers are all
// after that definition, so no forward declaration is strictly
// needed; the prototype is here so the function is visible next to
// the label helper it mirrors.
static void FBPApplyFakeFollowersToRichText(id holder);

static void FBPApplyVerifiedBadgeToLabel(UILabel *label) {
    // Fake followers first, independent of the badge toggle: the
    // subtitle rewrite is its own feature, so a label that is not
    // the subtitle costs one cheap pattern check here and nothing
    // more, and the badge checks below still run as before.
    FBPApplyFakeFollowersToLabel(label);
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

    // The badge sits just right of the rendered name, so it must not be
    // clipped by the label itself: a badge past the label's right edge
    // (common for centred profile names) would otherwise be cut off.
    label.clipsToBounds = NO;

    // Same -Werror note as FBPVerifiedBadgeLabelText above: the
    // label's attributed string must be read through id, never as a
    // direct `label.attributedText` access on the typed receiver.
    NSAttributedString *labelAttr = nil;
    if ([label respondsToSelector:@selector(attributedText)]) {
        id v = [(id)label attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) labelAttr = v;
    }
    NSAttributedString *attr = labelAttr.length
        ? labelAttr
        : [[NSAttributedString alloc] initWithString:text
                                          attributes:@{ NSFontAttributeName :
                                                            (label.font ?: [UIFont systemFontOfSize:17]) }];
    // A font-less attributed string measures at the ~12pt default
    // (build #11 log: top bar font=0, nameW=83) — normalise it with
    // the label's own font on the name range before measuring.
    attr = FBPAttributedStringByEnsuringFontForNameRange(attr, nameRange,
                                                         label.font ?: [UIFont systemFontOfSize:17]);
    NSTextAlignment alignment = FBPAlignmentInAttributedString(attr, nameRange, label.textAlignment);
    CGFloat layoutWidth = CGRectGetWidth(label.bounds);
    CGFloat startX = 0, endX = 0, lineMidY = 0, capMidY = 0;
    if (layoutWidth >= 20 &&
        FBPNameGeometryInAttributedString(attr, nameRange, layoutWidth, alignment,
                                          &startX, &endX, &lineMidY, &capMidY)) {
        // The badge goes right after the name's glyphs, on the name's
        // own line — not at the end of the whole text, and not centred
        // on the whole (multi-line) label, which is what dropped the
        // comment badge onto the URL line. Its centre sits on the
        // name's CAP-HEIGHT centre (root cause 12), not the line's
        // centre, sized to the name's font.
        UIFont *nameFont = FBPFontAtIndex(attr, nameRange.location);
        CGFloat size = FBPVerifiedBadgeSizeForFontSize(nameFont ? nameFont.pointSize : 0);
        CGFloat badgeY = capMidY - size / 2.0;
        // A cap-centred badge's top legitimately sits a few points
        // above its host's top (the badge is taller than the cap
        // height); only a wild placement is clamped, not any
        // negative y — clamping to 0 is what pushed the badge down
        // and made it read as "low" (root cause 12).
        if (badgeY < -6.0) badgeY = -6.0;
        FBPAttachLabelBadge(label, CGPointMake(endX + 4.0, badgeY),
                            endX - startX, nameFont ? nameFont.pointSize : 0);
        return;
    }
    // Fallback for a label that has no laid-out width yet (text set
    // before first layout): measure the name with its own per-run
    // fonts — not one font for the whole prefix — and centre the
    // badge on the FIRST line's CAP HEIGHT, not on the whole label:
    // centring on a two-line label's height is what put the comment
    // badge on the URL line. If the label has no height yet either,
    // the next layout pass retries with the geometry path above.
    UIFont *font = FBPFontAtIndex(attr, nameRange.location)
        ?: (label.font ?: [UIFont systemFontOfSize:17]);
    CGFloat size = FBPVerifiedBadgeSizeForFontSize(font.pointSize);
    CGFloat nameW = FBPNameAdvanceWidth(attr, nameRange);
    CGFloat beforeW = 0;
    if (nameRange.location > 0) {
        NSAttributedString *beforeAttr = [attr attributedSubstringFromRange:
            NSMakeRange(0, nameRange.location)];
        beforeW = ceil([beforeAttr boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                                 options:NSStringDrawingUsesLineFragmentOrigin
                                                 context:nil].size.width);
    }
    // Centre on the first line's CAP HEIGHT (root cause 12): the
    // first line's baseline sits at font.ascender from the label's
    // top, so the cap centre is ascender - capHeight/2. The old
    // code centred on the first line's height, which sits below
    // the cap centre. Same -6pt floor as the geometry path above.
    CGFloat badgeY = font.ascender - font.capHeight / 2.0 - size / 2.0;
    if (badgeY < -6.0) badgeY = -6.0;
    FBPAttachLabelBadge(label, CGPointMake(beforeW + nameW + 4.0, badgeY),
                        nameW, font.pointSize);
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

/// Where the string that displays `target` in a view comes from, for
/// measurement. `owner` is the view that owns the string; when
/// `ownerIsTextView` is YES that view's bounds are the text's layout
/// container, and when NO the string came from a layer or an
/// accessibility label on a container view, whose frame is NOT the
/// text's layout container (see FBPAttachBadgeForMatch). When the
/// string came from a layer, `textOffset`/`textWidth` carry that
/// layer's frame within the owner (see FBPAttributedStringFromLayers);
/// otherwise they are (0,0)/0.
typedef struct {
    NSAttributedString *attr;
    NSRange nameRange;
    UIView *owner;
    BOOL ownerIsTextView;
    CGFloat fontSize; // point size of the font at the name range (diagnostics)
    // Where the text actually sits inside `owner`, when the string came
    // from a text layer: the layer's frame within the owner view. (0,0)
    // and 0 mean "the owner's bounds are the layout container" (a
    // genuine text view, or a string with no layer). A comment's text
    // layer starts ~27pt inside its container, after the avatar —
    // ignoring that offset is what put the comment badge ~26pt short
    // (build #11 log).
    CGPoint textOffset;
    CGFloat textWidth;
} FBPNameSource;

static BOOL FBPNameSourceFromAttributedString(NSAttributedString *attr, NSString *target,
                                              UIView *owner, BOOL ownerIsTextView,
                                              UIFont *fallbackFont, FBPNameSource *out) {
    if (!attr.length) return NO;
    NSRange range;
    if (!FBPNameRangeInString(attr.string, target, &range)) return NO;
    // Normalise BEFORE measuring: a font-less string measures at the
    // ~12pt default (build #11 log: top bar font=0, nameW=83).
    NSAttributedString *useAttr = FBPAttributedStringByEnsuringFontForNameRange(attr, range, fallbackFont);
    UIFont *font = FBPFontAtIndex(useAttr, range.location);
    out->attr = useAttr;
    out->nameRange = range;
    out->owner = owner;
    out->ownerIsTextView = ownerIsTextView;
    out->fontSize = font ? font.pointSize : 0;
    out->textOffset = CGPointZero;
    out->textWidth = 0;
    return YES;
}

/// The shallowest descendant of `view` (BFS, capped) whose attributed
/// string contains `target`, or nil.
static UIView *FBPDescendantTextViewWithName(UIView *view, NSString *target) {
    NSMutableArray<UIView *> *queue = [NSMutableArray arrayWithObject:view];
    NSInteger visited = 0;
    while (queue.count && visited < 120) {
        UIView *candidate = queue[0];
        [queue removeObjectAtIndex:0];
        visited++;
        if (candidate != view) {
            NSAttributedString *attr = nil;
            if ([candidate respondsToSelector:@selector(attributedText)]) {
                id v = [(id)candidate attributedText];
                if ([v isKindOfClass:NSAttributedString.class]) attr = v;
            }
            if (!attr && [candidate respondsToSelector:@selector(attributedString)]) {
                id v = [(id)candidate attributedString];
                if ([v isKindOfClass:NSAttributedString.class]) attr = v;
            }
            if (attr.length) {
                NSRange r;
                if (FBPNameRangeInString(attr.string, target, &r)) return candidate;
            }
        }
        if (candidate.tag == kFBPVerifiedBadgeTag) continue;
        for (UIView *sub in candidate.subviews) [queue addObject:sub];
    }
    return nil;
}

/// An attributed string containing `target` from `layer` or one of its
/// sublayers (ComponentKit/Bloks paint text into layers — FBRichTextLayer
/// carries the attributed string — not into views), or nil. Capped so a
/// deep layer tree cannot stall a scan pass. The old version only
/// checked `attributedString` (cap 32): the post header and comment
/// strings were never found that way, so the resolver fell through to
/// the plain-string fallback with the BODY font (build #11 log: post
/// header font=15, comment font=13). This version also checks
/// `attributedText` and a CATextLayer's `string` (which may be an
/// NSAttributedString, or an NSString — then the string is built with
/// the layer's own font, bold on the name range), and returns the
/// layer that owned the string plus its frame offset within the
/// view's layer, so the caller can place the badge where the text
/// actually starts instead of at the view's left edge.
static NSAttributedString *FBPAttributedStringFromLayers(CALayer *layer, NSString *target,
                                                         CALayer **outLayer, CGPoint *outOffset,
                                                         UIFont *fallbackFont) {
    if (!layer) return nil;
    NSMutableArray<CALayer *> *queue = [NSMutableArray arrayWithObject:layer];
    NSInteger visited = 0;
    while (queue.count && visited < 128) {
        CALayer *candidate = queue[0];
        [queue removeObjectAtIndex:0];
        visited++;
        NSAttributedString *found = nil;
        if ([candidate respondsToSelector:@selector(attributedString)]) {
            id v = [(id)candidate attributedString];
            if ([v isKindOfClass:NSAttributedString.class]) found = v;
        }
        if (!found && [candidate respondsToSelector:@selector(attributedText)]) {
            id v = [(id)candidate attributedText];
            if ([v isKindOfClass:NSAttributedString.class]) found = v;
        }
        if (!found && [candidate isKindOfClass:CATextLayer.class]) {
            CATextLayer *textLayer = (CATextLayer *)candidate;
            id s = textLayer.string;
            if ([s isKindOfClass:NSAttributedString.class]) {
                found = s;
            } else if ([s isKindOfClass:NSString.class]) {
                // A CATextLayer with a plain string: build an attributed
                // string from the layer's own font (a CTFont when the
                // layer carries one, else its fontSize, bold on the
                // name range as Facebook renders it), falling back to
                // the view's best-guess font.
                CGFloat fontSize = textLayer.fontSize;
                UIFont *layerFontAsUIFont = nil;
                CFTypeRef layerFont = textLayer.font;
                if (layerFont && CFGetTypeID(layerFont) == CTFontGetTypeID()) {
                    layerFontAsUIFont = (__bridge UIFont *)layerFont;
                }
                UIFont *bodyFont = layerFontAsUIFont
                    ?: (fontSize > 0 ? [UIFont systemFontOfSize:fontSize]
                                     : (fallbackFont ?: [UIFont systemFontOfSize:17]));
                UIFont *nameFont = layerFontAsUIFont
                    ?: (fontSize > 0 ? [UIFont boldSystemFontOfSize:fontSize] : bodyFont);
                NSMutableAttributedString *built =
                    [[NSMutableAttributedString alloc] initWithString:(NSString *)s
                                                           attributes:@{ NSFontAttributeName : bodyFont }];
                NSRange nameRange;
                if (FBPNameRangeInString((NSString *)s, target, &nameRange)) {
                    [built addAttribute:NSFontAttributeName value:nameFont range:nameRange];
                }
                found = built;
            }
        }
        if (found) {
            NSRange r;
            if (FBPNameRangeInString(found.string, target, &r)) {
                if (outLayer) *outLayer = candidate;
                if (outOffset) {
                    // The layer's frame origin within the view's layer:
                    // sum the frame origins up the superlayer chain.
                    // (Bounds origins and transforms are assumed zero,
                    // as they are for Facebook's text layers.)
                    CGPoint offset = CGPointZero;
                    for (CALayer *l = candidate; l && l != layer; l = l.superlayer) {
                        offset.x += CGRectGetMinX(l.frame);
                        offset.y += CGRectGetMinY(l.frame);
                    }
                    *outOffset = offset;
                }
                return found;
            }
        }
        for (CALayer *sub in candidate.sublayers) [queue addObject:sub];
    }
    return nil;
}

/// Resolves how to measure the name in `view`: the attributed string to
/// lay out, the view that owns it, and whether that owner is a genuine
/// text view. Order: the view's own attributed string; a descendant
/// text view's; a layer's (attributedString, attributedText or
/// CATextLayer string, with the layer's frame as the text's origin);
/// a plain string with the view's best-guess font, the name range
/// BOLD as Facebook renders it. The 17pt fallback is what put the
/// profile badge 48pt short — the profile name renders at ~24pt, and
/// nothing in the old code ever looked past the hosting view for the
/// real font. The plain-string font is the BODY font (build #11 log:
/// post header font=15, comment font=13), so it is only ever a last
/// resort — the layer lookup above is what must find the real font.
static BOOL FBPResolveNameSource(UIView *view, NSString *target, FBPNameSource *out) {
    UIFont *fallbackFont = FBPBestGuessFontForView(view);
    // (a) The view's own attributed string.
    NSAttributedString *attr = nil;
    if ([view respondsToSelector:@selector(attributedText)]) {
        id v = [(id)view attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) attr = v;
    }
    if (!attr && [view respondsToSelector:@selector(attributedString)]) {
        id v = [(id)view attributedString];
        if ([v isKindOfClass:NSAttributedString.class]) attr = v;
    }
    if (attr && FBPNameSourceFromAttributedString(attr, target, view, YES, fallbackFont, out)) return YES;
    // (b) A descendant text view's attributed string.
    UIView *desc = FBPDescendantTextViewWithName(view, target);
    if (desc) {
        NSAttributedString *dattr = nil;
        if ([desc respondsToSelector:@selector(attributedText)]) {
            id v = [(id)desc attributedText];
            if ([v isKindOfClass:NSAttributedString.class]) dattr = v;
        }
        if (!dattr && [desc respondsToSelector:@selector(attributedString)]) {
            id v = [(id)desc attributedString];
            if ([v isKindOfClass:NSAttributedString.class]) dattr = v;
        }
        if (dattr && FBPNameSourceFromAttributedString(dattr, target, desc, YES, fallbackFont, out)) return YES;
    }
    // (c) A layer's attributed string (Bloks/ComponentKit paint layers),
    // with the layer's frame as the text's origin inside the view.
    CALayer *textLayer = nil;
    CGPoint layerOffset = CGPointZero;
    NSAttributedString *layerAttr = FBPAttributedStringFromLayers(view.layer, target,
                                                                  &textLayer, &layerOffset,
                                                                  fallbackFont);
    if (layerAttr && FBPNameSourceFromAttributedString(layerAttr, target, view, NO, fallbackFont, out)) {
        out->textOffset = layerOffset;
        if (textLayer && CGRectGetWidth(textLayer.frame) > 0) {
            out->textWidth = CGRectGetWidth(textLayer.frame);
        }
        return YES;
    }
    // (d)+(e)+(f) Plain string with a font. The name in Facebook
    // headers renders bold, a point or two larger than the body text
    // around it, so the name range gets the bold variant — building
    // the whole string with the (regular) body font is what measured
    // the post header at 15pt and the comment at 13pt.
    NSString *text = FBPViewDisplayText(view);
    if (!text) return NO;
    NSRange range;
    if (!FBPNameRangeInString(text, target, &range)) return NO;
    NSMutableAttributedString *plain = [[NSMutableAttributedString alloc] initWithString:text
                                                                               attributes:@{ NSFontAttributeName : fallbackFont }];
    [plain addAttribute:NSFontAttributeName
                  value:[UIFont boldSystemFontOfSize:fallbackFont.pointSize]
                  range:range];
    if (FBPNameSourceFromAttributedString(plain, target, view, NO, fallbackFont, out)) return YES;
    return NO;
}

#pragma mark - Inline badge (NSTextAttachment)

/// Marker attribute identifying the runs this tweak inserted inline
/// (the non-breaking-space run right after the name). It is how a
/// later scan pass knows the badge is already there (so it never
/// inserts a second one), and how the toggle-off cleanup finds the
/// runs to strip.
static NSString * const kFBPInlineBadgeAttribute = @"FBPVerifiedBadgeInline";

/// Deletes every run carrying the inline-badge marker from
/// `mutableAttr` (the spacer's non-breaking spaces).
static void FBPStripInlineBadgeRuns(NSMutableAttributedString *mutableAttr) {
    if (!mutableAttr.length) return;
    NSMutableArray<NSValue *> *ranges = [NSMutableArray array];
    [mutableAttr enumerateAttribute:kFBPInlineBadgeAttribute
                            inRange:NSMakeRange(0, mutableAttr.length)
                            options:0
                         usingBlock:^(id value, NSRange range, BOOL *stop) {
        if (value) [ranges addObject:[NSValue valueWithRange:range]];
    }];
    for (NSInteger i = (NSInteger)ranges.count - 1; i >= 0; i--) {
        [mutableAttr deleteCharactersInRange:ranges[(NSUInteger)i].rangeValue];
    }
}

/// YES when the string already carries this tweak's inline spacer
/// right after `nameRange`: a run of non-breaking spaces carrying the
/// marker attribute, starting immediately after the name.
/// (Root cause 11: the spacer used to be a non-breaking space plus an
/// NSTextAttachment character (U+FFFC); the attachment's real advance
/// under CoreText is ~15pt, not the 20pt its bounds claim, so the
/// spacer came up ~4pt short and the badge covered the next word.
/// The spacer is now non-breaking spaces only, whose advance CoreText
/// and TextKit agree on.)
static BOOL FBPStringHasInlineBadgeAfterName(NSAttributedString *attr, NSRange nameRange) {
    NSUInteger end = NSMaxRange(nameRange);
    if (end >= attr.length) return NO;
    if ([attr.string characterAtIndex:end] != 0x00A0) return NO;
    id marker = [attr attribute:kFBPInlineBadgeAttribute atIndex:end effectiveRange:NULL];
    return marker != nil;
}

/// The measured advance of the inline spacer run right after
/// `nameRange` in `attr` (0 when there is none): the width of the
/// marker run starting immediately after the name, measured with
/// TextKit. Used to centre the overlay in the spacer that is
/// actually in the string (which may be an older build's spacer),
/// and to decide whether an already-inline spacer needs upgrading.
static CGFloat FBPInlineSpacerAdvance(NSAttributedString *attr, NSRange nameRange) {
    NSUInteger end = NSMaxRange(nameRange);
    if (end >= attr.length) return 0;
    NSRange run;
    id marker = [attr attribute:kFBPInlineBadgeAttribute atIndex:end effectiveRange:&run];
    if (!marker) return 0;
    if (NSMaxRange(run) > attr.length) return 0;
    NSAttributedString *spacer = [attr attributedSubstringFromRange:run];
    CGSize size = [spacer boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                        options:NSStringDrawingUsesLineFragmentOrigin
                                        context:nil].size;
    return ceil(size.width);
}

/// How many line fragments `attr` needs in a `width`-wide container.
/// The inline badge must not push a single-line header onto a second
/// line the view is too short to show (a comment header is one 19pt
/// line in a 197pt view): when it would, the caller widens the view
/// first instead of truncating the header's tail.
static NSInteger FBPLineCountForAttributedString(NSAttributedString *attr, CGFloat width) {
    if (!attr.length || width < 20) return 0;
    NSTextStorage *storage = [[NSTextStorage alloc] initWithAttributedString:attr];
    NSLayoutManager *manager = [[NSLayoutManager alloc] init];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:CGSizeMake(width, CGFLOAT_MAX)];
    container.lineFragmentPadding = 0;
    [manager addTextContainer:container];
    [storage addLayoutManager:manager];
    [manager ensureLayoutForTextContainer:container];
    NSInteger lines = 0;
    CGFloat lastY = -1000000.0;
    for (NSUInteger i = 0; i < manager.numberOfGlyphs; i++) {
        CGRect frag = [manager lineFragmentRectForGlyphAtIndex:i effectiveRange:NULL];
        if (fabs(CGRectGetMinY(frag) - lastY) > 0.5) { lines++; lastY = CGRectGetMinY(frag); }
    }
    return lines;
}

/// A settable attributed string for `view`: the view itself, a
/// descendant text view, or a text layer — whichever first offers
/// BOTH a getter and a setter for the string that contains `target`.
/// The LEM experiment in the build #12 log proved this exists for the
/// exact views that need it: FBRichTextComponentView 330x40 (post
/// header) and 121x22 (top bar) both logged get=1/set=1 with
/// inline=2. `outAttr` is the string as read.
typedef struct {
    id holder;
    BOOL holderIsLayer;
    BOOL useAttributedTextSetter; // view/descendant via setAttributedText:
    BOOL useLayerStringProperty;  // CATextLayer .string
    NSAttributedString *attr;
} FBPInlineHolder;

static BOOL FBPFindInlineHolder(UIView *view, NSString *target, FBPInlineHolder *out) {
    // (a) The view itself.
    if ([view respondsToSelector:@selector(attributedString)]) {
        id v = [(id)view attributedString];
        if ([v isKindOfClass:NSAttributedString.class]) {
            NSRange r;
            if ([view respondsToSelector:@selector(setAttributedString:)] &&
                FBPNameRangeInString(((NSAttributedString *)v).string, target, &r)) {
                out->holder = view; out->holderIsLayer = NO;
                out->useAttributedTextSetter = NO; out->useLayerStringProperty = NO;
                out->attr = v;
                return YES;
            }
        }
    }
    if ([view respondsToSelector:@selector(attributedText)]) {
        id v = [(id)view attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) {
            NSRange r;
            if ([view respondsToSelector:@selector(setAttributedText:)] &&
                FBPNameRangeInString(((NSAttributedString *)v).string, target, &r)) {
                out->holder = view; out->holderIsLayer = NO;
                out->useAttributedTextSetter = YES; out->useLayerStringProperty = NO;
                out->attr = v;
                return YES;
            }
        }
    }
    // (b) A descendant text view.
    UIView *desc = FBPDescendantTextViewWithName(view, target);
    if (desc) {
        if ([desc respondsToSelector:@selector(attributedString)]) {
            id v = [(id)desc attributedString];
            if ([v isKindOfClass:NSAttributedString.class] &&
                [desc respondsToSelector:@selector(setAttributedString:)]) {
                out->holder = desc; out->holderIsLayer = NO;
                out->useAttributedTextSetter = NO; out->useLayerStringProperty = NO;
                out->attr = v;
                return YES;
            }
        }
        if ([desc respondsToSelector:@selector(attributedText)]) {
            id v = [(id)desc attributedText];
            if ([v isKindOfClass:NSAttributedString.class] &&
                [desc respondsToSelector:@selector(setAttributedText:)]) {
                out->holder = desc; out->holderIsLayer = NO;
                out->useAttributedTextSetter = YES; out->useLayerStringProperty = NO;
                out->attr = v;
                return YES;
            }
        }
    }
    // (c) A text layer. FBRichTextLayer exposes attributedString plus
    // setAttributedString: (LEM badge probe in the log); a CATextLayer
    // exposes the `string` property.
    CALayer *textLayer = nil;
    CGPoint offset = CGPointZero;
    NSAttributedString *layerAttr = FBPAttributedStringFromLayers(view.layer, target,
                                                                  &textLayer, &offset,
                                                                  FBPBestGuessFontForView(view));
    if (layerAttr && textLayer) {
        if ([textLayer respondsToSelector:@selector(setAttributedString:)]) {
            out->holder = textLayer; out->holderIsLayer = YES;
            out->useAttributedTextSetter = NO; out->useLayerStringProperty = NO;
            out->attr = layerAttr;
            return YES;
        }
        if ([textLayer isKindOfClass:CATextLayer.class]) {
            out->holder = textLayer; out->holderIsLayer = YES;
            out->useAttributedTextSetter = NO; out->useLayerStringProperty = YES;
            out->attr = layerAttr;
            return YES;
        }
    }
    return NO;
}

/// Writes `string` back through the holder's setter and asks for a
/// redraw. The setter is invoked through id (never a direct access on
/// a typed receiver, same -Werror note as the rest of this file).
static void FBPInlineHolderSetString(FBPInlineHolder *holder, NSAttributedString *string) {
    if (holder->useLayerStringProperty) {
        ((CATextLayer *)holder->holder).string = string;
    } else if (holder->useAttributedTextSetter) {
        [(id)holder->holder setAttributedText:string];
    } else {
        [(id)holder->holder setAttributedString:string];
    }
    if (holder->holderIsLayer) {
        [(CALayer *)holder->holder setNeedsDisplay];
    } else {
        [(UIView *)holder->holder setNeedsDisplay];
        [(UIView *)holder->holder setNeedsLayout];
    }
}

/// The font size and colour the subtitle in `view` paints with, for
/// the fake-followers overlay. The Bloks subtitle exposes no
/// attributed string, so there is nothing to measure directly; these
/// are the only places its style survives: a CATextLayer in the
/// view's layer tree (its font and foregroundColor), a TextKit
/// storage or a `font` property on the view or a descendant, else
/// the 15pt secondary-text fallback (Facebook's profile subtitle
/// size). A height-based guess is deliberately NOT used: a 25pt
/// subtitle view is a 15pt line with padding, and dividing its
/// height by 1.15 would overshoot to ~22pt.
/// Two corrections from the build #32 screenshot, where the fake
/// line rendered ~19pt against a 15pt real line and ghosted beside
/// it instead of covering it:
///   * A CATextLayer ignores `fontSize` when its `font` is a CTFont:
///     the CTFont's own size is what renders. Copying the CTFont
///     with `fontSize` (as before) produced a 19pt fake font from
///     a 15pt CTFont, so the CTFont's size (CTFontGetSize) wins.
///   * The first CATextLayer in the tree is not necessarily the
///     subtitle's own: when `displayText` is given, prefer a layer
///     whose string IS that line, else fall back to the first layer
///     with a size.
static void FBPSubtitleStyleForView(UIView *view, NSString *displayText,
                                    UIFont **outFont, UIColor **outColor) {
    CATextLayer *firstTextLayer = nil;
    CATextLayer *matchingTextLayer = nil;
    NSMutableArray<CALayer *> *layers = [NSMutableArray arrayWithObject:view.layer];
    NSInteger visited = 0;
    while (layers.count && visited < 64) {
        CALayer *layer = layers[0];
        [layers removeObjectAtIndex:0];
        visited++;
        if ([layer isKindOfClass:CATextLayer.class]) {
            CATextLayer *textLayer = (CATextLayer *)layer;
            if (!firstTextLayer && textLayer.fontSize > 0) firstTextLayer = textLayer;
            if (displayText.length && !matchingTextLayer) {
                NSString *layerString = nil;
                id s = textLayer.string;
                if ([s isKindOfClass:NSString.class]) layerString = s;
                else if ([s isKindOfClass:NSAttributedString.class]) layerString = ((NSAttributedString *)s).string;
                if (layerString.length &&
                    ([layerString isEqualToString:displayText] ||
                     [displayText rangeOfString:layerString].location != NSNotFound ||
                     [layerString rangeOfString:displayText].location != NSNotFound)) {
                    matchingTextLayer = textLayer;
                }
            }
            if (matchingTextLayer) break;
        }
        for (CALayer *sub in layer.sublayers) [layers addObject:sub];
    }
    CATextLayer *textLayer = matchingTextLayer ?: firstTextLayer;
    if (textLayer) {
        UIFont *font = nil;
        CFTypeRef layerFont = textLayer.font;
        if (layerFont && CFGetTypeID(layerFont) == CTFontGetTypeID()) {
            // The CTFont's own size is what the layer renders at;
            // fontSize is ignored for a CTFont-backed layer.
            font = (__bridge_transfer UIFont *)CTFontCreateCopyWithAttributes(
                (CTFontRef)layerFont, CTFontGetSize((CTFontRef)layerFont), NULL, NULL);
        }
        if (!font && textLayer.fontSize > 0) font = [UIFont systemFontOfSize:textLayer.fontSize];
        if (font && outFont) *outFont = font;
        if (outColor && textLayer.foregroundColor) {
            *outColor = [UIColor colorWithCGColor:textLayer.foregroundColor];
        }
        if (font || textLayer.foregroundColor) return;
    }
    NSMutableArray<UIView *> *views = [NSMutableArray arrayWithObject:view];
    visited = 0;
    while (views.count && visited < 120) {
        UIView *candidate = views[0];
        [views removeObjectAtIndex:0];
        visited++;
        if ([candidate respondsToSelector:@selector(textStorage)]) {
            id storage = [(id)candidate textStorage];
            if ([storage isKindOfClass:NSAttributedString.class] &&
                ((NSAttributedString *)storage).length > 0) {
                NSAttributedString *attr = (NSAttributedString *)storage;
                UIFont *font = FBPFontAtIndex(attr, 0);
                if (font) {
                    if (outFont) *outFont = font;
                    if (outColor) {
                        id color = [attr attribute:NSForegroundColorAttributeName
                                           atIndex:0 effectiveRange:NULL];
                        if ([color isKindOfClass:UIColor.class]) *outColor = color;
                    }
                    return;
                }
            }
        }
        if ([candidate respondsToSelector:@selector(font)]) {
            UIFont *v = (UIFont *)[(id)candidate font];
            if ([v isKindOfClass:UIFont.class]) {
                if (outFont) *outFont = v;
                return;
            }
        }
        for (UIView *sub in candidate.subviews) [views addObject:sub];
    }
    if (outFont) *outFont = [UIFont systemFontOfSize:15];
    if (outColor) *outColor = [UIColor secondaryLabelColor];
}

// The overlay for `view` (a subtitle half), if one was placed: kept
// as an associated object on the view so a re-layout that moves the
// view still finds its overlay instead of orphaning it. The view
// retains the overlay; the overlay never retains the view.
static char kFBPFakeFollowersOverlayKey;

/// The view the followers overlay is attached to: the nearest cell
/// ancestor's contentView when the subtitle lives in a collection or
/// table cell (the profile header is a
/// FBComponentHostingCollectionViewCell), else the subtitle view's
/// superview. The glyphs are NOT drawn inside the subtitle view's
/// subtree — Bloks paints them through a text layer attached higher
/// up the cell — so an overlay that is only frontmost inside the
/// subtitle view's immediate parent still sits BELOW the real text
/// (build #32 screenshot: the real "1 ..." shows cleanly on top of
/// the fake line, the fake glyphs only peeking out where they run
/// past the real ones). A direct child of the cell's contentView,
/// brought to front, paints above every layer in the cell.
static UIView *FBPSubtitleOverlayHostForView(UIView *view) {
    for (UIView *v = view.superview; v; v = v.superview) {
        if ([v isKindOfClass:UICollectionViewCell.class] ||
            [v isKindOfClass:UITableViewCell.class]) {
            if ([v respondsToSelector:@selector(contentView)]) {
                UIView *content = [(id)v contentView];
                if (content) return content;
            }
            return v;
        }
    }
    return view.superview;
}

/// Removes the fake-followers overlay for the subtitle half in
/// `view`, if one is on its superview: the real number shows again.
/// Found through the association first, then by frame origin (a
/// straggler from before the association existed). Logs
/// class/frame/geometry only, never text.
static void FBPRemoveFakeFollowersOverlayForView(UIView *view) {
    UIView *parent = FBPSubtitleOverlayHostForView(view);
    UILabel *associated = objc_getAssociatedObject(view, &kFBPFakeFollowersOverlayKey);
    if (associated) {
        objc_setAssociatedObject(view, &kFBPFakeFollowersOverlayKey, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (associated.superview) {
            [associated removeFromSuperview];
            FBPDiag(@"fakeFollowers", @"overlay removed %@ frame=(%.0f,%.0f,%.0f,%.0f)",
                    NSStringFromClass([view class]),
                    CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                    CGRectGetWidth(view.frame), CGRectGetHeight(view.frame));
        }
    }
    if (!parent) return;
    // The overlay lives in the resolved host's coordinates, so the
    // straggler sweep compares against the view's frame converted
    // into that host — not view.frame, which is in the immediate
    // parent's coordinates.
    CGRect viewFrameInHost = [view convertRect:view.bounds toView:parent];
    for (UIView *sub in [parent.subviews copy]) {
        if (sub.tag != kFBPFakeFollowersOverlayTag) continue;
        if (sub == (UIView *)associated) continue;
        if (fabs(CGRectGetMinX(sub.frame) - CGRectGetMinX(viewFrameInHost)) > 2.0 ||
            fabs(CGRectGetMinY(sub.frame) - CGRectGetMinY(viewFrameInHost)) > 2.0) continue;
        [sub removeFromSuperview];
        FBPDiag(@"fakeFollowers", @"overlay removed %@ frame=(%.0f,%.0f,%.0f,%.0f)",
                NSStringFromClass([view class]),
                CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                CGRectGetWidth(view.frame), CGRectGetHeight(view.frame));
    }
}

/// Covers the subtitle half in `view` with an opaque label showing
/// `fakeLine` — the WHOLE line with the number replaced, not just
/// the number. A number-only patch would eat the following word
/// whenever the fake number is wider than the real one (the user's
/// "199" over the real "1" would hide the "d" of "dang theo doi");
/// the whole line reproduces the rest identically, so visually only
/// the number changes. The label is a subview of the subtitle's
/// overlay host (FBPSubtitleOverlayHostForView: the cell's
/// contentView when the subtitle lives in a cell, else the view's
/// superview), at the view's frame converted into that host — so it
/// is not clipped to the view's width (a long fake line may run past
/// it) and it scrolls and dies with the header. The host matters:
/// the real glyphs are painted by a text layer attached higher up
/// the cell than the subtitle view's immediate parent, so an overlay
/// attached there sits below the real text (build #32 ghosting);
/// a direct child of the cell's contentView, brought to front, is
/// above every layer in the cell. Font/colour come from the
/// subtitle's own style when resolvable, else 15pt secondary text;
/// the backdrop is the nearest non-clear background up the ancestor
/// chain, so the real number hides behind the same colour the
/// header paints on. `realLine` is the line the view actually shows
/// (for the width check below). Repositioned/restyled in place when
/// the prefs or the layout change. Logs class/frame/geometry only,
/// never text.
static void FBPPlaceFakeFollowersOverlay(UIView *view, NSString *fakeLine, NSString *realLine) {
    UIView *parent = FBPSubtitleOverlayHostForView(view);
    if (!parent || !fakeLine.length) return;
    UIFont *font = nil;
    UIColor *color = nil;
    FBPSubtitleStyleForView(view, realLine, &font, &color);
    if (!font) font = [UIFont systemFontOfSize:15];
    if (!color) color = [UIColor secondaryLabelColor];
    // Width check (build #32): the view is sized for its real text,
    // so a resolved font that makes the real line wider than its view
    // is provably too big — the fake line then renders larger than
    // the real one and ghosts beside it instead of covering it.
    // Shrink it to fit, allowing a few points of trailing
    // side-bearing/rounding slack. Only ever shrinks.
    if (realLine.length && CGRectGetWidth(view.bounds) > 0) {
        CGFloat realWidth = ceil([realLine sizeWithAttributes:@{ NSFontAttributeName : font }].width);
        CGFloat fitWidth = CGRectGetWidth(view.bounds) - 4.0;
        if (fitWidth > 0 && realWidth > fitWidth) {
            CGFloat calibratedSize = font.pointSize * fitWidth / realWidth;
            FBPDiag(@"fakeFollowers", @"overlay font calibrated %@ %.0f -> %.0f viewW=%.0f",
                    NSStringFromClass([view class]), font.pointSize, calibratedSize,
                    CGRectGetWidth(view.bounds));
            font = [font fontWithSize:calibratedSize];
        }
    }
    CGFloat lineWidth = ceil([fakeLine sizeWithAttributes:@{ NSFontAttributeName : font }].width) + 2.0;
    UIColor *backdrop = nil;
    for (UIView *v = view; v; v = v.superview) {
        UIColor *bg = v.backgroundColor;
        if (bg && ![bg isEqual:UIColor.clearColor]) { backdrop = bg; break; }
    }
    if (!backdrop) backdrop = [UIColor systemBackgroundColor];
    CGRect viewFrameInHost = [view convertRect:view.bounds toView:parent];
    if (CGRectGetWidth(viewFrameInHost) <= 0 || CGRectGetHeight(viewFrameInHost) <= 0) return;
    CGRect frame = CGRectMake(CGRectGetMinX(viewFrameInHost), CGRectGetMinY(viewFrameInHost),
                              lineWidth, CGRectGetHeight(viewFrameInHost));
    UILabel *overlay = objc_getAssociatedObject(view, &kFBPFakeFollowersOverlayKey);
    if (overlay && overlay.superview != parent) {
        [overlay removeFromSuperview];
        overlay = nil;
    }
    if (!overlay) {
        for (UIView *sub in parent.subviews) {
            if (sub.tag != kFBPFakeFollowersOverlayTag) continue;
            if (![sub isKindOfClass:UILabel.class]) continue;
            if (fabs(CGRectGetMinX(sub.frame) - CGRectGetMinX(frame)) > 2.0 ||
                fabs(CGRectGetMinY(sub.frame) - CGRectGetMinY(frame)) > 2.0) continue;
            overlay = (UILabel *)sub;
            break;
        }
    }
    if (overlay) {
        BOOL changed = ![overlay.text isEqualToString:fakeLine] ||
                       !CGRectEqualToRect(overlay.frame, frame) ||
                       overlay.font.pointSize != font.pointSize ||
                       ![overlay.font.fontName isEqualToString:font.fontName] ||
                       ![overlay.textColor isEqual:color] ||
                       ![overlay.backgroundColor isEqual:backdrop];
        if (!changed) return;
        overlay.text = fakeLine;
        overlay.font = font;
        overlay.textColor = color;
        overlay.backgroundColor = backdrop;
        overlay.frame = frame;
        [parent bringSubviewToFront:overlay];
        overlay.layer.zPosition = 1000;
        objc_setAssociatedObject(view, &kFBPFakeFollowersOverlayKey, overlay,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        FBPDiag(@"fakeFollowers", @"overlay refreshed %@ frame=(%.0f,%.0f,%.0f,%.0f) viewFrame=(%.0f,%.0f,%.0f,%.0f) font=%.0f host=%@",
                NSStringFromClass([view class]),
                CGRectGetMinX(frame), CGRectGetMinY(frame),
                CGRectGetWidth(frame), CGRectGetHeight(frame),
                CGRectGetMinX(viewFrameInHost), CGRectGetMinY(viewFrameInHost),
                CGRectGetWidth(viewFrameInHost), CGRectGetHeight(viewFrameInHost),
                font.pointSize, NSStringFromClass([parent class]));
        return;
    }
    overlay = [[UILabel alloc] initWithFrame:frame];
    overlay.tag = kFBPFakeFollowersOverlayTag;
    overlay.text = fakeLine;
    overlay.font = font;
    overlay.textColor = color;
    overlay.backgroundColor = backdrop;
    overlay.opaque = YES;
    overlay.numberOfLines = 1;
    overlay.textAlignment = NSTextAlignmentLeft;
    overlay.userInteractionEnabled = NO;
    [parent addSubview:overlay];
    [parent bringSubviewToFront:overlay];
    overlay.layer.zPosition = 1000;
    if (![parent isKindOfClass:UIScrollView.class] &&
        ![parent isKindOfClass:UICollectionViewCell.class] &&
        ![parent isKindOfClass:UITableViewCell.class]) {
        parent.clipsToBounds = NO;
    }
    objc_setAssociatedObject(view, &kFBPFakeFollowersOverlayKey, overlay,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    FBPDiag(@"fakeFollowers", @"overlay placed %@ frame=(%.0f,%.0f,%.0f,%.0f) viewFrame=(%.0f,%.0f,%.0f,%.0f) font=%.0f host=%@",
            NSStringFromClass([view class]),
            CGRectGetMinX(frame), CGRectGetMinY(frame),
            CGRectGetWidth(frame), CGRectGetHeight(frame),
            CGRectGetMinX(viewFrameInHost), CGRectGetMinY(viewFrameInHost),
            CGRectGetWidth(viewFrameInHost), CGRectGetHeight(viewFrameInHost),
            font.pointSize, NSStringFromClass([parent class]));
}

/// Same rewrite for a rich-text view (FBRichTextComponentView) or a
/// text layer (FBRichTextLayer). Build #28 proved the old version
/// Plain-text fallback for the followers rewrite (build #30): the
/// profile subtitle lives in Bloks views (BKBloksFlexboxView /
/// FoATextKitView) whose text no attributed-string API exposes —
/// the build #29 log had no follower lines at all, while the badge
/// still reads the profile name from the same views through
/// FBPViewDisplayText. So check the view's display text here: a
/// plain `text` property is rewritten through setText:, a TextKit
/// storage through its own editing calls, and a text that only lives
/// in the accessibility label logs `seen` with its source instead
/// of staying silent. Text fields are never touched. Only called
/// from FBPApplyFakeFollowersToRichText, after the
/// attributed-string paths found nothing. The scan visits every
/// view, so each subtitle half ("1 người theo dõi" and
/// "1 đang theo dõi", separate views) gets its own call and its own
/// number replaced independently.
static void FBPApplyFakeFollowersToPlainText(UIView *view) {
    if (!view) return;
    if ([view isKindOfClass:UITextField.class] || [view isKindOfClass:UITextView.class]) return;
    NSString *displayText = FBPViewDisplayText(view);
    if (!displayText.length) return;
    if (!FBPTextHasFollowersLine(displayText)) return;
    NSArray<NSArray *> *edits = FBPFakeFollowersEdits(displayText);
    // A plain `text` property whose value is the display text:
    // rewrite the numbers through its setter.
    NSString *plainText = nil;
    if ([view respondsToSelector:@selector(text)]) {
        id v = [(id)view text];
        if ([v isKindOfClass:NSString.class]) plainText = v;
    }
    if (plainText.length && [plainText isEqualToString:displayText] &&
        [view respondsToSelector:@selector(setText:)] && edits) {
        NSString *replaced = FBPStringByApplyingFakeFollowersEdits(plainText, edits);
        if (replaced) {
            [(id)view setText:replaced];
            FBPDiag(@"fakeFollowers", @"replaced plain text %@ frame=(%.0f,%.0f,%.0f,%.0f)",
                    NSStringFromClass([view class]),
                    CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                    CGRectGetWidth(view.frame), CGRectGetHeight(view.frame));
            return;
        }
    }
    // A TextKit storage whose string is the display text: mutate
    // the storage and the view re-renders from it.
    if ([view respondsToSelector:@selector(textStorage)] && edits) {
        id storage = [(id)view textStorage];
        if ([storage isKindOfClass:NSMutableAttributedString.class] &&
            [[(NSAttributedString *)storage string] isEqualToString:displayText]) {
            NSString *replaced = FBPStringByApplyingFakeFollowersEdits(displayText, edits);
            if (replaced) {
                NSMutableAttributedString *s = (NSMutableAttributedString *)storage;
                [s beginEditing];
                for (NSArray *edit in edits) [s replaceCharactersInRange:[edit[0] rangeValue] withString:edit[1]];
                [s endEditing];
                FBPDiag(@"fakeFollowers", @"replaced text storage %@ frame=(%.0f,%.0f,%.0f,%.0f)",
                        NSStringFromClass([view class]),
                        CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                        CGRectGetWidth(view.frame), CGRectGetHeight(view.frame));
                return;
            }
        }
    }
    // No writable path (the Bloks subtitle: the text lives only in
    // the accessibility label, build #30). Cover it with an opaque
    // overlay showing the fake line instead of staying silent — see
    // FBPPlaceFakeFollowersOverlay. Only when the fake line differs
    // from the real one; when it does not (the fake count already
    // equals the real one), drop any overlay left from an earlier
    // count instead. A line carrying BOTH markers is a container's
    // combined label, not one subtitle half's own line — the halves
    // carry one marker each, and the scan visits them separately,
    // so covering the container would put the full line at the
    // container's origin, which is not where the subtitle starts.
    // Likewise a real line far wider than its view is not this
    // view's own line (the view is sized for its text).
    if (edits) {
        NSString *replaced = FBPStringByApplyingFakeFollowersEdits(displayText, edits);
        if (replaced) {
            BOOL hasFollowersMarker =
                ([displayText rangeOfString:@"người theo dõi" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [displayText rangeOfString:@"followers" options:NSCaseInsensitiveSearch].location != NSNotFound);
            BOOL hasFollowingMarker =
                ([displayText rangeOfString:@"đang theo dõi" options:NSCaseInsensitiveSearch].location != NSNotFound ||
                 [displayText rangeOfString:@"Following" options:NSCaseInsensitiveSearch].location != NSNotFound);
            if (hasFollowersMarker && hasFollowingMarker) {
                FBPLogFakeFollowersSeenOnce(view, @"combined");
                return;
            }
            UIFont *measureFont = nil;
            FBPSubtitleStyleForView(view, displayText, &measureFont, NULL);
            if (!measureFont) measureFont = [UIFont systemFontOfSize:15];
            CGFloat realWidth = ceil([displayText sizeWithAttributes:@{ NSFontAttributeName : measureFont }].width);
            if (realWidth > CGRectGetWidth(view.bounds) * 1.6 + 8.0) {
                FBPLogFakeFollowersSeenOnce(view, @"wide");
                return;
            }
            FBPPlaceFakeFollowersOverlay(view, replaced, displayText);
            return;
        }
        FBPRemoveFakeFollowersOverlayForView(view);
    }
    // The line was reached but there is nothing writable here:
    // record where the text lives (attr = an attributed string
    // with no setter, text = a plain property with no setter,
    // accessibility = label only) so the next log says so.
    NSString *source = @"accessibility";
    if ([view respondsToSelector:@selector(attributedText)]) {
        id v = [(id)view attributedText];
        if ([v isKindOfClass:NSAttributedString.class] && ((NSAttributedString *)v).length) source = @"attr";
    }
    if ([source isEqualToString:@"accessibility"] && [view respondsToSelector:@selector(attributedString)]) {
        id v = [(id)view attributedString];
        if ([v isKindOfClass:NSAttributedString.class] && ((NSAttributedString *)v).length) source = @"attr";
    }
    if ([source isEqualToString:@"accessibility"] && plainText.length) source = @"text";
    FBPLogFakeFollowersSeenOnce(view, source);
}

/// could not see the profile subtitle: it only ever read the
/// holder's OWN attributed string, but the subtitle lives where the
/// name does — in a descendant text view or a text layer — so on the
/// profile header it found nothing and returned silently (no
/// follower lines in the log at all). Resolve the settable string
/// the same way the inline badge does: own string, descendant text
/// view, or text layer, and write back through that holder's
/// setter. A non-view holder (a layer passed straight from its
/// setter hook) keeps the old direct read. The shared guard keeps a
/// write from re-entering its own setter hook.
static void FBPApplyFakeFollowersToRichText(id holder) {
    static BOOL applying = NO;
    if (applying) return;
    if (!holder) return;
    // Our own overlay label is already fake: never rewrite it.
    if ([holder isKindOfClass:UIView.class] && ((UIView *)holder).tag == kFBPFakeFollowersOverlayTag) return;
    if ([holder isKindOfClass:UIView.class]) {
        UIView *view = (UIView *)holder;
        if (FBPViewIsInOwnSettings(view) || FBPViewIsInAlert(view)) return;
        // Cheap gates first: with the feature off (the default) this
        // costs two pref reads per view and no hierarchy walk. The
        // overlay must be removed on these paths too (build #31):
        // turning the toggle off or clearing the counts has to bring
        // the real number back, and the overlay is our own view —
        // nothing else removes it.
        if (!FBPEnabled(FBPKeyFakeFollowers)) {
            FBPRemoveFakeFollowersOverlayForView(view);
            return;
        }
        NSString *followerCount = [FBPPrefs.shared stringForKey:FBPKeyFakeFollowerCount];
        NSString *followingCount = [FBPPrefs.shared stringForKey:FBPKeyFakeFollowingCount];
        if (!followerCount.length && !followingCount.length) {
            FBPRemoveFakeFollowersOverlayForView(view);
            return;
        }
        FBPInlineHolder inlineHolder;
        BOOL found = FBPFindInlineHolder(view, @"người theo dõi", &inlineHolder);
        if (!found) found = FBPFindInlineHolder(view, @"followers", &inlineHolder);
        if (found) {
            NSString *text = inlineHolder.attr.string;
            NSArray<NSArray *> *edits = FBPFakeFollowersEdits(text);
            if (edits) {
                NSString *replaced = FBPStringByApplyingFakeFollowersEdits(text, edits);
                if (replaced) {
                    NSMutableAttributedString *workingAttr = [inlineHolder.attr mutableCopy];
                    for (NSArray *edit in edits) {
                        [workingAttr replaceCharactersInRange:[edit[0] rangeValue] withString:edit[1]];
                    }
                    applying = YES;
                    FBPInlineHolderSetString(&inlineHolder, workingAttr);
                    applying = NO;
                    FBPDiag(@"fakeFollowers", @"replaced rich text %@ frame=(%.0f,%.0f,%.0f,%.0f)",
                            NSStringFromClass([view class]),
                            CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                            CGRectGetWidth(view.frame), CGRectGetHeight(view.frame));
                    return;
                }
            }
            if (FBPTextHasFollowersLine(text)) FBPLogFakeFollowersSeenOnce(view, @"rich");
            return;
        }
        // No settable holder for this view: fall through to the
        // direct read below, which covers views whose string is only
        // on the view itself.
    }
    NSAttributedString *attr = nil;
    BOOL useAttributedText = NO;
    if ([holder respondsToSelector:@selector(attributedText)]) {
        id v = [(id)holder attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) { attr = v; useAttributedText = YES; }
    }
    if (!attr && [holder respondsToSelector:@selector(attributedString)]) {
        id v = [(id)holder attributedString];
        if ([v isKindOfClass:NSAttributedString.class]) attr = v;
    }
    if (!attr.length) {
        // No attributed string anywhere on this holder: try the
        // plain-text fallback (build #30) for view holders. Layer
        // holders have no display text to fall back to.
        if ([holder isKindOfClass:UIView.class]) FBPApplyFakeFollowersToPlainText((UIView *)holder);
        return;
    }
    NSString *text = attr.string;
    NSArray<NSArray *> *edits = FBPFakeFollowersEdits(text);
    if (!edits) {
        if ([holder isKindOfClass:UIView.class] && FBPTextHasFollowersLine(text)) {
            FBPLogFakeFollowersSeenOnce((UIView *)holder, @"rich-direct");
        }
        return;
    }
    NSString *replaced = FBPStringByApplyingFakeFollowersEdits(text, edits);
    if (!replaced) return;
    NSMutableAttributedString *workingAttr = [attr mutableCopy];
    for (NSArray *edit in edits) {
        [workingAttr replaceCharactersInRange:[edit[0] rangeValue] withString:edit[1]];
    }
    applying = YES;
    if (useAttributedText && [holder respondsToSelector:@selector(setAttributedText:)]) {
        [(id)holder setAttributedText:workingAttr];
    } else if ([holder respondsToSelector:@selector(setAttributedString:)]) {
        [(id)holder setAttributedString:workingAttr];
    }
    applying = NO;
    // A layer has no frame log in view terms, so only the class is recorded.
    FBPDiag(@"fakeFollowers", @"replaced rich text %@", NSStringFromClass([holder class]));
}

/// Reads the holder's string back after a set, for verification.
static NSAttributedString *FBPInlineHolderGetString(FBPInlineHolder *holder) {
    if (holder->useLayerStringProperty) {
        id s = ((CATextLayer *)holder->holder).string;
        if ([s isKindOfClass:NSAttributedString.class]) return s;
        return nil;
    }
    if ([holder->holder respondsToSelector:@selector(attributedString)]) {
        id v = [(id)holder->holder attributedString];
        if ([v isKindOfClass:NSAttributedString.class]) return v;
    }
    if ([holder->holder respondsToSelector:@selector(attributedText)]) {
        id v = [(id)holder->holder attributedText];
        if ([v isKindOfClass:NSAttributedString.class]) return v;
    }
    return nil;
}

/// Inserts the badge INLINE into the matched view's attributed string
/// (a run of non-breaking spaces right after the name), so the
/// following text reflows to the right of the badge instead of being
/// covered by an overlay. Only for "mixed" strings — a name followed
/// by more text on the same line (a post header, a comment header).
/// An exact string (top bar, profile name) keeps the overlay, which
/// is already correct there and has nothing after the name to cover.
/// Returns YES when the badge is inline (inserted just now, or
/// already there). On any failure returns NO and the caller falls
/// back to the overlay. `layoutWidth` is the text's layout container
/// width from the overlay geometry (the layer's frame, or the owner's
/// bounds). On success, `*outSpacerAdvance` (when non-NULL) is the
/// advance of the spacer that is actually in the string, so the
/// caller can centre the overlay in it.
/// NOTE (root cause 10, revised by root cause 11): the inline insert
/// is only a SPACER — CoreText never paints an NSTextAttachment
/// image, so the caller draws the visible badge as an overlay in the
/// spacer's gap. The spacer is non-breaking spaces only: the
/// attachment's real advance under CoreText is ~15pt, not its 20pt
/// bounds, so it came up ~4pt short and the badge covered the next
/// word. Non-breaking spaces are glyphs CoreText and TextKit measure
/// identically, so the advance the fit check sees is the advance the
/// screen shows.
static BOOL FBPInlineBadgeForMatch(UIView *view, NSString *target, FBPNameSource *source,
                                   CGFloat layoutWidth, CGFloat *outSpacerAdvance) {
    FBPInlineHolder holder;
    if (!FBPFindInlineHolder(view, target, &holder)) return NO;
    NSAttributedString *current = holder.attr;
    // Work on a copy with any earlier inline badge stripped: the scan
    // re-runs, and a second insertion would stack badges. The strip
    // only removes runs after the name, so the name range below is
    // valid for the original string too.
    NSMutableAttributedString *working = [current mutableCopy];
    FBPStripInlineBadgeRuns(working);
    NSRange nameRange;
    if (!FBPNameRangeInString(working.string, target, &nameRange)) return NO;
    // Mixed only: text after the name (past any spaces) means an
    // overlay would cover it. An exact string keeps the overlay.
    NSUInteger after = NSMaxRange(nameRange);
    while (after < working.length &&
           [[NSCharacterSet whitespaceCharacterSet] characterIsMember:[working.string characterAtIndex:after]]) after++;
    if (after >= working.length) return NO;
    BOOL wasInline = FBPStringHasInlineBadgeAfterName(current, nameRange);
    UIFont *nameFont = FBPFontAtIndex(working, nameRange.location)
        ?: (source->fontSize > 0 ? [UIFont boldSystemFontOfSize:source->fontSize]
                                 : [UIFont boldSystemFontOfSize:17]);
    CGFloat size = FBPVerifiedBadgeSizeForFontSize(nameFont.pointSize);
    // The insertion: non-breaking spaces ONLY (root cause 11). The
    // spacer's total advance must be the badge width plus a small gap
    // on each side (4pt before, 4pt after), so the following word
    // starts clear of the overlay. Non-breaking spaces are
    // glyphs both CoreText and TextKit measure the same way, so the
    // advance the fit check sees is the advance the screen shows —
    // unlike the attachment, whose real CoreText advance (~15pt) is
    // ~5pt short of its 20pt bounds. The original space after the
    // name is still there, so the next word keeps its gap too.
    NSAttributedString *oneNBSP = [[NSAttributedString alloc]
        initWithString:@"\u00A0"
            attributes:@{ NSFontAttributeName : nameFont }];
    CGFloat nbspW = [oneNBSP boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                           options:NSStringDrawingUsesLineFragmentOrigin
                                           context:nil].size.width;
    if (nbspW <= 0) nbspW = nameFont.pointSize * 0.25;
    CGFloat wantedAdvance = size + 8.0;
    NSInteger nbspCount = (NSInteger)ceil(wantedAdvance / nbspW);
    if (nbspCount < 1) nbspCount = 1;
    NSMutableString *spacerString = [NSMutableString stringWithCapacity:(NSUInteger)nbspCount];
    for (NSInteger i = 0; i < nbspCount; i++) [spacerString appendString:@"\u00A0"];
    NSAttributedString *insertion = [[NSAttributedString alloc]
        initWithString:spacerString
            attributes:@{ NSFontAttributeName : nameFont,
                          kFBPInlineBadgeAttribute : @YES }];
    CGFloat insertedAdvance = ceil([insertion boundingRectWithSize:CGSizeMake(CGFLOAT_MAX, CGFLOAT_MAX)
                                                            options:NSStringDrawingUsesLineFragmentOrigin
                                                            context:nil].size.width);
    if (outSpacerAdvance) *outSpacerAdvance = insertedAdvance;
    NSMutableAttributedString *modified = [working mutableCopy];
    [modified insertAttributedString:insertion atIndex:NSMaxRange(nameRange)];
    // Fit: the badge must not push a single-line header onto a second
    // line the view is too short to show. When it would, widen the
    // view that owns the text container by the inserted advance —
    // a comment header is one 19pt line in a 197pt view with empty
    // space to its right, so widening keeps it on one line instead
    // of clipping "Tác giả". A centred container (profile) never
    // reaches here: its string is exact, not mixed. When the
    // container is not tied to a view at all, there is nothing safe
    // to widen, so fall back to the overlay instead.
    NSInteger beforeLines = FBPLineCountForAttributedString(working, layoutWidth);
    NSInteger afterLines = FBPLineCountForAttributedString(modified, layoutWidth);
    if (afterLines > beforeLines) {
        UIView *containerView = source->ownerIsTextView ? source->owner : view;
        if (!source->ownerIsTextView && source->textWidth <= 0) return NO;
        UIWindow *keyWindow = FBPVerifiedBadgeKeyWindow();
        CGFloat containerRight = keyWindow
            ? [containerView convertPoint:CGPointMake(CGRectGetMaxX(containerView.bounds), 0)
                                         toView:keyWindow].x
            : 0;
        if (keyWindow && containerRight + insertedAdvance + 4 > CGRectGetWidth(keyWindow.bounds)) return NO;
        CGRect frame = containerView.frame;
        frame.size.width += insertedAdvance + 4;
        containerView.frame = frame;
        [containerView setNeedsLayout];
        CGFloat widenedWidth = layoutWidth + insertedAdvance + 4;
        afterLines = FBPLineCountForAttributedString(modified, widenedWidth);
        if (afterLines > beforeLines) {
            // Already inline and still wrapping (the frame was reset
            // by a re-layout): leave the inline badge alone rather
            // than stacking an overlay on top of it. The overlay is
            // centred in the spacer that is actually there.
            if (wasInline) {
                if (outSpacerAdvance) *outSpacerAdvance = FBPInlineSpacerAdvance(current, nameRange);
                return YES;
            }
            return NO;
        }
    }
    if (wasInline) {
        // Already inline: keep the existing spacer when its advance
        // already matches the new one (steady state — no redundant
        // set, no re-render). When it does not (a spacer left by an
        // older build, e.g. the NBSP+attachment spacer whose real
        // CoreText advance is ~4pt short), fall through and install
        // the new spacer instead.
        CGFloat existingAdvance = FBPInlineSpacerAdvance(current, nameRange);
        if (fabs(existingAdvance - insertedAdvance) <= 1.0) {
            if (outSpacerAdvance) *outSpacerAdvance = existingAdvance;
            return YES;
        }
    }
    FBPInlineHolderSetString(&holder, modified);
    // Verify by reading back: the spacer must be right after the name.
    // A holder that silently drops the set (a component re-rendering
    // from its model) fails here, and the caller falls back to the overlay.
    NSAttributedString *readBack = FBPInlineHolderGetString(&holder);
    if (!readBack) return NO;
    NSRange verifyRange;
    if (!FBPNameRangeInString(readBack.string, target, &verifyRange)) return NO;
    if (!FBPStringHasInlineBadgeAfterName(readBack, verifyRange)) return NO;
    FBPDiag(@"verifiedBadge", @"attach inline view=%@ frame=(%.0f,%.0f,%.0f,%.0f) size=%.0f nameW=%.0f font=%.0f layoutW=%.0f layerOff=(%.0f,%.0f)",
            NSStringFromClass([view class]),
            CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
            CGRectGetWidth(view.frame), CGRectGetHeight(view.frame),
            size, FBPNameAdvanceWidth(working, nameRange),
            nameFont.pointSize, layoutWidth, source->textOffset.x, source->textOffset.y);
    return YES;
}

/// Strips this tweak's inline badge from `view`'s string (toggle-off
/// cleanup). No-op when the view has no inline badge.
static void FBPRemoveInlineBadgeForView(UIView *view, NSString *target) {
    if ([view isKindOfClass:UILabel.class]) return; // fast path owns labels; they never go inline.
    FBPInlineHolder holder;
    if (!FBPFindInlineHolder(view, target, &holder)) return;
    NSMutableAttributedString *working = [holder.attr mutableCopy];
    NSUInteger before = working.length;
    FBPStripInlineBadgeRuns(working);
    if (working.length == before) return;
    FBPInlineHolderSetString(&holder, working);
}

/// Attaches the badge for one matching view, as a subview of the view's
/// SUPERVIEW — never of the view itself, because the view may be a
/// hosting view whose layer paints the text and whose own subviews would
/// be clipped or ignored. The badge sits 4pt right of the end of the
/// name's glyphs, on the name's own line (superview coordinates).
static void FBPAttachBadgeForMatch(UIView *view, NSString *target) {
    UIView *superview = view.superview;
    if (!superview || superview.tag == kFBPVerifiedBadgeTag) return;
    // A badge painted onto the view itself by an older build is stale now
    // that badges live on the superview; drop it so it cannot double up.
    // (Direct children only — a recursive lookup would delete a
    // fast-path badge on a label nested inside this view.)
    FBPRemoveVerifiedBadgeFromView(view);

    FBPNameSource source;
    if (!FBPResolveNameSource(view, target, &source)) return;
    NSTextAlignment alignment = FBPAlignmentInAttributedString(source.attr, source.nameRange,
                                                               NSTextAlignmentNatural);
    // The text's layout container, in superview coordinates. A genuine
    // text view lays its text out in its own bounds, so the container
    // is the owner's bounds. A container view (Bloks/flexbox) does
    // not: its text is laid out by its parent, so a centred paragraph
    // is centred in the superview — the profile name is centred on
    // the screen, not in its 329pt-wide view — while a left-aligned
    // paragraph starts at the container's own left edge.
    CGFloat layoutWidth;
    CGPoint origin;
    // The profile main name is the only surface laid out as a centred
    // paragraph in its superview (root cause 16): track it so the
    // 2pt lift below touches that path only.
    BOOL isCentredContainerLayout = NO;
    if (source.ownerIsTextView) {
        layoutWidth = CGRectGetWidth(source.owner.bounds);
        origin = [superview convertPoint:CGPointZero fromView:source.owner];
    } else if (source.textWidth > 0) {
        // The string came from a text layer: the layer's frame is the
        // text's own layout container, wherever it sits inside the
        // view. A comment's text layer starts ~27pt inside its
        // container, after the avatar — using the view's bounds
        // instead is what put the comment badge ~26pt short (build
        // #11 log). The layer's frame already reflects centring too,
        // so the alignment simulation inside that width is exact.
        layoutWidth = source.textWidth;
        origin = [superview convertPoint:CGPointZero fromView:source.owner];
        origin.x += source.textOffset.x;
        origin.y += source.textOffset.y;
    } else if (alignment == NSTextAlignmentCenter) {
        layoutWidth = CGRectGetWidth(superview.bounds);
        origin = CGPointMake(0, [superview convertPoint:CGPointZero fromView:source.owner].y);
        isCentredContainerLayout = YES;
    } else {
        layoutWidth = CGRectGetWidth(source.owner.bounds);
        origin = [superview convertPoint:CGPointZero fromView:source.owner];
    }
    CGFloat startX = 0, endX = 0, lineMidY = 0, capMidY = 0;
    if (!FBPNameGeometryInAttributedString(source.attr, source.nameRange, layoutWidth, alignment,
                                           &startX, &endX, &lineMidY, &capMidY)) return;
    // A view cannot display a name far wider than itself. When the
    // measured name is much wider than the view, the match came from
    // an accessibility label on a control that merely DESCRIBES the
    // post/comment — a 44x44 touch component (nameW=119, badge at
    // (121,86)), a 54x46 announcing control (nameW=126, the
    // comment's second badge) and a 40x40 plain view (nameW=119,
    // badge at (513,93), off-screen) in build #11's log — not from
    // text the view renders. Reject those instead of badging thin
    // air. Genuine text views pass easily: the profile name is 170pt
    // in a 175pt view, the post header 106pt in a 330pt view.
    if (endX - startX > CGRectGetWidth(view.bounds) * 1.5 + 8.0) return;
    CGFloat size = FBPVerifiedBadgeSizeForFontSize(source.fontSize);
    CGFloat badgeX = origin.x + endX + 4.0;
    // Centre on the name's CAP HEIGHT (root cause 12), not the line's
    // used-rect midY: the used rect spans ascender to descender, so
    // its centre sits below the cap centre and the badge read as
    // "low". A cap-centred badge's top legitimately sits a few points
    // above its host's top (the comment's view sits at y=-4, so its
    // ideal top is ~-6pt in superview coordinates); only a wild
    // placement is clamped, not any negative y — clamping to 0 is
    // what pushed the badge down.
    CGFloat badgeY = origin.y + capMidY - size / 2.0;
    // Root cause 16: the profile main-name badge reads ~2pt too low
    // against its name while the top-bar badge sits level. Lift the
    // profile path only; post/comment and top-bar badges keep their
    // cap-height centre. The lift is a Settings value now
    // (Appearance > "Nâng tích lên (điểm)"), default 2pt and
    // clamped to -2..10pt, so the user can nudge it without a
    // rebuild; the behaviour is unchanged until they do.
    // Build #28 proved the old gate wrong: the lift was applied only
    // when `isCentredContainerLayout` was YES, but that is set only
    // in the plain-string branch — the profile name resolves from
    // its own attributed string (or a layer), so its layoutW is the
    // view's own 175pt, its origin.x is 77 (not 0), and the gate
    // never fires: lift=10 saved, badge y=7, the unlifted centre.
    // Detect the profile surface from the paragraph alignment OR
    // from the geometry itself: a name whose centre sits on its
    // container's centre with space on both sides is centred.
    // Left-aligned headers start at x=0, and a name that fills its
    // container (top bar, 121pt in 121pt) has no space around it,
    // so neither can pass both halves of the geometric check.
    CGFloat profileNameW = endX - startX;
    BOOL geometricallyCentred = (fabs((startX + endX) / 2.0 - layoutWidth / 2.0) <= 3.0 &&
                                 (layoutWidth - profileNameW) >= 3.0);
    BOOL isProfileMainName = isCentredContainerLayout ||
                             alignment == NSTextAlignmentCenter ||
                             geometricallyCentred;
    CGFloat appliedLift = 0;
    if (isProfileMainName) {
        CGFloat lift = [FBPPrefs.shared doubleForKey:FBPKeyFakeVerifiedLift];
        if (lift < -2.0) lift = -2.0;
        if (lift > 10.0) lift = 10.0;
        appliedLift = lift;
        badgeY -= lift;
    }
    if (badgeY < -6.0) badgeY = -6.0;
    // Inline first for mixed strings (a name followed by more text):
    // the badge goes INTO the string, so the following text reflows
    // to its right instead of being covered by an overlay.
    //   * Root cause 10 — the inline attachment is INVISIBLE. The
    //     insert reserves the space (build #14 log 15:26: "attach
    //     inline" for the post header AND the comment; screenshots
    //     15:26-15:28 show "Phung The Anh [gap] đã cập nhật..." and
    //     "Phung The Anh [gap] · 1 ngày · Tác giả" with the following
    //     text pushed right but NO blue check in the gap). Facebook's
    //     rich text views paint with CoreText (FBRichTextLayer /
    //     CTFramesetter), which lays out the attachment run and
    //     reserves its advance but never paints an
    //     NSTextAttachment image the way UIKit TextKit does — the
    //     attachment's image is simply never drawn. So the inline
    //     insert is kept as a SPACER (it is what pushes the following
    //     text right), and the visible badge is drawn as an overlay
    //     centred in its gap (root cause 11: the spacer is sized to
    //     the badge plus 4pt on each side, so the badge sits ~4-5pt
    //     after the name's end, not right after one space). The overlay
    //     reuses the same badge image, size and window-wide dedupe
    //     as the plain overlay below, so one occurrence never shows
    //     two badges. When the inline insert is stripped (toggle
    //     off), the scan's cleanup sweep removes this overlay too,
    //     because its host is no longer wanted by any kept match.
    CGFloat spacerAdvance = 0;
    BOOL inlineDone = FBPInlineBadgeForMatch(view, target, &source, layoutWidth, &spacerAdvance);
    CGPoint badgePoint;
    if (inlineDone) {
        // Centre the badge in the spacer's advance (root cause 11):
        // the spacer starts at the name's end and is `spacerAdvance`
        // wide, so the badge starts half the leftover on each side.
        // The old code put it right after one non-breaking space,
        // but the spacer is ~28pt wide and the badge only 20pt, so
        // the next word starts ~28pt after the name end — putting
        // the badge at name-end + ~4pt left its right edge on the
        // first ~1pt of the next word.
        CGFloat gapBefore = (spacerAdvance - size) / 2.0;
        if (gapBefore < 2.0) gapBefore = 2.0;
        CGFloat maxGapBefore = spacerAdvance - size - 2.0;
        if (maxGapBefore > 2.0 && gapBefore > maxGapBefore) gapBefore = maxGapBefore;
        badgePoint = CGPointMake(origin.x + endX + gapBefore, badgeY);
    } else {
        badgePoint = CGPointMake(badgeX, badgeY);
    }
    // Second net: never attach a badge off-screen horizontally. A
    // badge whose centre lands outside the key window (the 40x40
    // view's badge computed to x=513 on a 430pt screen) is a
    // parasitic match even if the width check above passed. Vertical
    // is allowed: a cell scrolled off-screen still owns its badge,
    // which scrolls back with it.
    UIWindow *keyWindow = FBPVerifiedBadgeKeyWindow();
    if (keyWindow) {
        CGPoint badgeCentre = [superview convertPoint:CGPointMake(badgePoint.x + size / 2.0,
                                                                  badgePoint.y + size / 2.0)
                                               toView:keyWindow];
        if (badgeCentre.x < -8 || badgeCentre.x > CGRectGetWidth(keyWindow.bounds) + 8) return;
    }

    // The badge must not be clipped by its host, but a scroll/collection
    // view clips for a reason (its content scrolls under its bounds), so
    // leave those alone — the badge sits inside their bounds in practice.
    if (![superview isKindOfClass:UIScrollView.class] &&
        ![superview isKindOfClass:UICollectionViewCell.class] &&
        ![superview isKindOfClass:UITableViewCell.class]) {
        superview.clipsToBounds = NO;
    }
    // Same-line dedupe: the fast path may already have badged this
    // occurrence (the header is rendered by two parallel text views).
    // If that badge is at (approximately) the right place, leave it;
    // if it is misplaced, drop it and attach the correct one.
    UIView *existing = FBPExistingBadgeForOccurrence(superview, badgePoint);
    if (existing) {
        CGPoint centre = [existing convertPoint:CGPointMake(CGRectGetMidX(existing.bounds),
                                                            CGRectGetMidY(existing.bounds))
                                                toView:nil];
        // Compare CENTRES (see FBPAttachLabelBadge): the old code
        // compared the existing badge's centre with the new badge's
        // top-left point, which is always ~size/2 away.
        CGPoint targetCentre = [superview convertPoint:CGPointMake(badgePoint.x + size / 2.0,
                                                                   badgePoint.y + size / 2.0)
                                               toView:nil];
        BOOL wellPlaced = (fabs(centre.x - targetCentre.x) <= 6.0 &&
                          fabs(centre.y - targetCentre.y) <= 6.0);
        // Root cause 13: a well-placed badge only suppresses this
        // attach when it is live. A stale badge on a rebuilt cell's
        // old host is dropped so this host gets its own badge instead
        // of the live header keeping a bare gap.
        // Build #31 (root cause 13 is back): a well-placed LIVE badge
        // on ANOTHER host still must not suppress this host's own
        // badge. The dedupe search excludes badges on this host, so
        // `existing` is always elsewhere — and that host can vanish
        // at any moment (navigation pop, cell reuse / re-parenting),
        // leaving this host with the inline spacer and no visible
        // check: the profile-feed header's bare gap (build #30 log:
        // "attach inline" with no following overlay, over and over,
        // while the 286pt detail header kept its own). So a
        // successful refresh no longer returns: this host gets its
        // own badge too. The refresh puts the other badge exactly on
        // the target window point, and this host's badge lands on the
        // same point, so the two overlap exactly and the user sees
        // one check; when the other host goes away, this host's badge
        // is still there. FBPAttachBadgeAtPoint reuses this host's
        // existing badge when there is one, so the steady state is
        // one silent reposition per pass, not a new badge per pass.
        BOOL refreshedElsewhere = NO;
        if (wellPlaced && FBPBadgeIsLiveForTarget(existing, target)) {
            // Live-update: a colour/icon/size/lift change must reach
            // a badge that is already on screen — returning here used
            // to freeze the old blue check (and any lift inside the
            // 6pt well-placed window) until the host was rebuilt.
            // Refresh it in place; if it is the wrong kind for the
            // current icon, drop it so a fresh one attaches below.
            refreshedElsewhere = FBPRefreshBadgeInPlace(existing, superview, badgePoint, size);
        }
        if (!refreshedElsewhere) [existing removeFromSuperview];
    }
    if (FBPAttachBadgeAtPoint(superview, badgePoint, size)) {
        FBPTraceFire("verifiedBadge.attached.superview");
        // Route tells the next log which path placed this badge:
        // "inline+overlay" means the inline spacer pushed the text
        // right and this overlay is the visible check in its gap;
        // "superview" is the plain overlay (exact strings, or the
        // inline insert failed).
        NSString *route = inlineDone ? @"inline+overlay" : @"superview";
        FBPDiag(@"verifiedBadge", @"attach %@ %@ view=%@ frame=(%.0f,%.0f,%.0f,%.0f) badge=(%.0f,%.0f) size=%.0f spacer=%.0f nameW=%.0f font=%.0f layoutW=%.0f layerOff=(%.0f,%.0f) lift=%.0f color=%@ iconCustom=%d",
                route, NSStringFromClass([superview class]), NSStringFromClass([view class]),
                CGRectGetMinX(view.frame), CGRectGetMinY(view.frame),
                CGRectGetWidth(view.frame), CGRectGetHeight(view.frame),
                badgePoint.x, badgePoint.y, size, inlineDone ? spacerAdvance : 0, endX - startX, source.fontSize, layoutWidth,
                source.textOffset.x, source.textOffset.y, appliedLift, FBPVerifiedBadgeColorName(), FBPVerifiedBadgeIconIsCustom() ? 1 : 0);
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

/// YES when a direct child of `host` still carries this tweak's inline
/// spacer right after `target` in its settable string. The spacer
/// lives in the string, so it survives its overlay badge being
/// removed — a spacer without a badge is the bare-gap state (root
/// cause 11b). Only direct children are checked: a badge's host IS
/// the matched view's superview, so the view that owns the spacer is
/// one of its direct children.
static BOOL FBPHostHasInlineSpacer(UIView *host, NSString *target) {
    if (!host || !target) return NO;
    for (UIView *child in host.subviews) {
        if (child.tag == kFBPVerifiedBadgeTag) continue;
        FBPInlineHolder holder;
        if (!FBPFindInlineHolder(child, target, &holder)) continue;
        NSRange nameRange;
        if (!FBPNameRangeInString(holder.attr.string, target, &nameRange)) continue;
        if (FBPStringHasInlineBadgeAfterName(holder.attr, nameRange)) return YES;
    }
    return NO;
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

    // Fake-followers prefs, logged once per launch (build #30): the
    // build #29 log had no follower lines at all, so this proves the
    // prefs were read even when the subtitle is never reached.
    static BOOL loggedFollowerPrefs = NO;
    if (!loggedFollowerPrefs) {
        loggedFollowerPrefs = YES;
        FBPDiag(@"fakeFollowers", @"prefs toggle=%d hasFollowers=%d hasFollowing=%d",
                FBPEnabled(FBPKeyFakeFollowers) ? 1 : 0,
                ([FBPPrefs.shared stringForKey:FBPKeyFakeFollowerCount].length > 0) ? 1 : 0,
                ([FBPPrefs.shared stringForKey:FBPKeyFakeFollowingCount].length > 0) ? 1 : 0);
    }

    BOOL enabled = FBPEnabled(FBPKeyFakeVerifiedBadge);
    NSString *target = enabled ? FBPVerifiedBadgeTargetName() : nil;
    // The stored name, independent of the toggle: a cleanup-only pass
    // (toggle off) still needs it to find and strip inline badges.
    NSString *storedName = FBPVerifiedBadgeTargetName();

    NSMutableArray<UIView *> *stack = [NSMutableArray arrayWithObject:window];
    NSMutableArray<UIView *> *matches = [NSMutableArray array];
    NSMutableArray<UIView *> *badgeHosts = [NSMutableArray array];
    NSInteger visited = 0;

    while (stack.count) {
        UIView *view = stack.lastObject;
        [stack removeLastObject];
        if (++visited > 4000) break;
        // Never scan a badge — or our own followers overlay (its text
        // is already fake, and it must not be re-matched or re-written).
        if (view.tag == kFBPVerifiedBadgeTag || view.tag == kFBPFakeFollowersOverlayTag) continue;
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

        // The profile subtitle line ("1 người theo dõi · ...") is
        // rewritten here too, so a toggle turned on after the text
        // landed still takes effect on the next scan pass. This sits
        // outside the badge-toggle chain below on purpose: the
        // followers toggle is independent of the badge toggle.
        FBPApplyFakeFollowersToRichText(view);

        if (!target) {
            // Cleanup-only pass: no matching, just sweep stale badges below.
            // (Still descend into subviews.) Inline badges are stripped
            // too, when the stored name still matches the view.
            if (storedName) {
                NSRange cleanupRange;
                NSString *cleanupText = nil;
                if (FBPViewMatchesName(view, storedName, &cleanupRange, &cleanupText)) {
                    FBPRemoveInlineBadgeForView(view, storedName);
                }
            }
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
        if (candidate.superview) [wantedHosts addObject:candidate.superview];
    }

    for (NSUInteger i = 0; i < kept.count; i++) {
        FBPAttachBadgeForMatch(kept[i], target);
    }

    // Stale sweep: drop badges whose host is not wanted by any kept match.
    // Only hosts actually match-checked on this pass are in badgeHosts now,
    // so a host the pass never reached keeps its badge.
    for (UIView *host in badgeHosts) {
        if ([wantedHosts containsObject:host]) continue;
        // Root cause 11b: never sweep a badge whose host still
        // carries the inline spacer — the spacer is the string's own
        // record that this occurrence is badged, and removing the
        // badge while the spacer stays leaves a bare gap with no
        // check (build #15, profile-feed header). The badge is kept
        // and repositioned on the next attach pass instead. The
        // toggle-off cleanup pass (target == nil) is exempt: it
        // strips the spacers first, so this guard cannot block it.
        BOOL hasSpacer = FBPHostHasInlineSpacer(host, storedName);
        if (target && hasSpacer) continue;
        // Build #31: log the removal (class/frame only) so the next
        // log shows when an overlay was swept away. A spacer-bearing
        // host must never reach this line while the toggle is on
        // (the guard above keeps it), so spacer=1 here would prove
        // the guard failed; in the toggle-off cleanup pass the
        // spacers were stripped first, so spacer=1 there would prove
        // a strip was missed.
        FBPDiag(@"verifiedBadge", @"sweep removed %@ frame=(%.0f,%.0f,%.0f,%.0f) spacer=%d",
                NSStringFromClass([host class]),
                CGRectGetMinX(host.frame), CGRectGetMinY(host.frame),
                CGRectGetWidth(host.frame), CGRectGetHeight(host.frame),
                hasSpacer ? 1 : 0);
        FBPRemoveVerifiedBadgeFromView(host);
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

/// Immediate attach for a view whose text just landed (root cause 17).
/// The debounced scan + 0.75s throttle meant the badge only appeared
/// ~1-3s after the page opened. Attaching directly to the view that
/// just got its text skips both waits, so the badge is there in the
/// same runloop as the text — level with the name from the first
/// frame, not popping in later. Safe to call from a setter, mirroring
/// the UILabel fast path: FBPAttachBadgeForMatch bails when there is
/// no match or the geometry is implausible (a zero frame before
/// layout), the dedupe/liveness check prevents a second badge, and
/// the debounced scan remains as a backstop. The re-entrancy guard
/// matters because the inline insert sets the holder's string, which
/// re-enters this view's setter hook; the nested call is skipped and
/// the outer attach finishes first.
static void FBPAttachBadgeForViewIfMatch(UIView *view) {
    static BOOL attaching = NO;
    if (attaching) return;
    if (!view || !view.window) return; // not on screen yet; mounting triggers the scan
    if (!FBPEnabled(FBPKeyFakeVerifiedBadge)) return;
    NSString *target = FBPVerifiedBadgeTargetName();
    if (!target) return;
    attaching = YES;
    FBPAttachBadgeForMatch(view, target);
    attaching = NO;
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

// Root cause 17, continued: the text can be set before the label
// joins a window (a header built off-screen), so the setter hooks
// above run while there is no window and the direct attach bails —
// the badge then waits for the debounced scan. Attaching directly
// when the label gains a window closes that gap; the window-wide
// dedupe keeps this from doubling the fast-path badge.
- (void)didMoveToWindow {
    %orig;
    FBPAttachBadgeForViewIfMatch((UIView *)self);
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

- (void)prepareForReuse {
    %orig;
    // An overlay attached to this cell's contentView (the fake
    // followers subtitle patch) must not linger when the cell is
    // reused for other content.
    for (UIView *host in @[ self.contentView, self ]) {
        for (UIView *sub in [host.subviews copy]) {
            if (sub.tag == kFBPFakeFollowersOverlayTag) [sub removeFromSuperview];
        }
    }
}

%end

// The header text arrives asynchronously: the cell mounts and lays out
// before the model sets the name, so every mount/layout/appear trigger
// can fire before there is anything to badge — the first scan then
// finds nothing, and nothing re-triggers until an incidental layout
// or scroll ~4-5s later (root cause 14: the user reports post/comment
// badges only appear after waiting 4-5s). Hook the rich-text setters
// so a scan is requested the moment the text lands. The request is
// debounced (0.3s) and the scan throttled (0.75s), so a burst of sets
// costs one pass. The layer hook is best-effort: if Facebook sets the
// string on the layer rather than the view, the view hook never fires.
// Root cause 17: requesting a scan was still not fast enough — the
// debounce + throttle + window walk left the badge popping in 1-3s
// after the page opened. The setters now ALSO attach directly to the
// view whose text just landed (FBPAttachBadgeForViewIfMatch), so the
// badge is there in the same runloop as the text; the scan request
// stays as a backstop for views whose frame was not final yet.
%hook FBRichTextComponentView

- (void)setAttributedString:(NSAttributedString *)attributedString {
    %orig;
    FBPAttachBadgeForViewIfMatch((UIView *)self);
    FBPRequestVerifiedBadgeScan();
    FBPApplyFakeFollowersToRichText((id)self);
}

- (void)setAttributedText:(NSAttributedString *)attributedText {
    %orig;
    FBPAttachBadgeForViewIfMatch((UIView *)self);
    FBPRequestVerifiedBadgeScan();
    FBPApplyFakeFollowersToRichText((id)self);
}

// Root cause 17, continued: same window gap as the UILabel hook
// above — text set before the view joins a window bails the direct
// attach, so the badge waits for the debounced scan. Attach directly
// when the view gains a window instead. FBRichTextComponentView is
// forward-declared, so the window is checked inside
// FBPAttachBadgeForViewIfMatch (after the cast to UIView *), never
// as `self.window` here.
- (void)didMoveToWindow {
    %orig;
    FBPAttachBadgeForViewIfMatch((UIView *)self);
}

%end

%hook FBRichTextLayer

- (void)setAttributedString:(NSAttributedString *)attributedString {
    %orig;
    // Best-effort immediate attach: a view-backed layer's delegate is
    // its view (the profile name's Bloks text paints through a layer).
    // When the delegate is not a view, the debounced scan below is the
    // backstop.
    // FBRichTextLayer is forward-declared: reach its delegate untyped.
    id delegate = [(id)self delegate];
    if ([delegate isKindOfClass:UIView.class]) FBPAttachBadgeForViewIfMatch((UIView *)delegate);
    FBPRequestVerifiedBadgeScan();
    FBPApplyFakeFollowersToRichText((id)self);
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
