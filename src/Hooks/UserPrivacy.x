//
//  UserPrivacy.x
//  NeoFreeBird
//
//  Display-only privacy controls. Keep the underlying user/status models intact
//  so links, IDs, tap actions and account operations continue working.
//

#import "HookHelpers.h"
#import <QuartzCore/QuartzCore.h>

// These accessors are present in the app's ObjC UI classes (X 12.3).
@interface TTAStatusAuthorView (BHTUserPrivacyLabels)
@property (nonatomic, readonly) UILabel* fullNameLabel;
@property (nonatomic, readonly) UILabel* usernameLabel;
@end

@interface T1UserView : UIView
@property (nonatomic, readonly) UILabel* fullNameLabel;
@property (nonatomic, readonly) UILabel* userNameLabel;
@end

// This scope is deliberately UI-only. The existing global preferences and
// model/layout-state hooks keep their previous semantics.
static __weak UIViewController* BHTForYouHome;
static __weak UIView* BHTForYouTabStrip;
static BOOL BHTForYouSelected;
static char kBHTForYouConversation;
static BOOL BHTTabRefreshQueued;
static BOOL BHTForYouRefreshQueued;
static CFTimeInterval BHTLastForYouScan;
static void BHTVisitPrivacySubviews(UIView* view);

static BOOL BHTIsForYouTitle(NSString* title) {
    if (![title isKindOfClass:NSString.class]) return NO;
    NSString* value = [[title stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet] lowercaseString];
    return [@[@"for you", @"foryou", @"for_you", @"sana özel", @"senin için"]
        containsObject:value];
}

static void BHTRecordSelectedTitle(NSString* title, BOOL* forYou, BOOL* other) {
    if (![title isKindOfClass:NSString.class] || !title.length) return;
    if (BHTIsForYouTitle(title)) *forYou = YES;
    else *other = YES;
}

// Only inspect the real home navigation accessory, never the feed text.
// Require an explicit selected trait/control state; do not guess tab index.
static void BHTScanHomeTabs(id element, BOOL inheritedSelected, NSUInteger depth,
                           NSUInteger* budget, BOOL* forYou, BOOL* other) {
    if (!element || depth > 10 || !*budget) return;
    --*budget;
    if ([element isKindOfClass:UIView.class]) {
        UIView* view = element;
        // Scrolling may hide the tab strip. Its selected state can still be valid.
        // Unknown/ambiguous scans never clear the last confirmed selection.
        if ([view isKindOfClass:UISegmentedControl.class]) {
            UISegmentedControl* segmented = (UISegmentedControl*)view;
            NSInteger index = segmented.selectedSegmentIndex;
            if (index >= 0 && (NSUInteger)index < segmented.numberOfSegments) {
                BHTRecordSelectedTitle([segmented titleForSegmentAtIndex:index],
                                       forYou, other);
            }
            return;
        }
        BOOL selected = inheritedSelected ||
            ((view.accessibilityTraits & UIAccessibilityTraitSelected) != 0) ||
            ([view isKindOfClass:UIControl.class] && ((UIControl*)view).selected);
        if (selected) {
            NSString* title = nil;
            if ([view isKindOfClass:UIButton.class]) title = ((UIButton*)view).currentTitle;
            else if ([view isKindOfClass:UILabel.class]) title = ((UILabel*)view).text;
            if (!title.length) title = view.accessibilityLabel;
            if (!title.length && BHTIsForYouTitle(view.accessibilityIdentifier)) {
                title = view.accessibilityIdentifier;
            }
            if (title.length) {
                BHTRecordSelectedTitle(title, forYou, other);
                return;
            }
        }
        for (UIView* child in view.subviews) {
            BHTScanHomeTabs(child, selected, depth + 1, budget, forYou, other);
        }
        // Some Swift tabs expose selected virtual accessibility elements rather
        // than UIKit controls. Inspect only actual UIAccessibilityElements.
        if (!selected && [view.accessibilityElements isKindOfClass:NSArray.class]) {
            for (id child in view.accessibilityElements) {
                if ([child isKindOfClass:UIAccessibilityElement.class]) {
                    BHTScanHomeTabs(child, NO, depth + 1, budget, forYou, other);
                }
            }
        }
    } else if ([element isKindOfClass:UIAccessibilityElement.class]) {
        UIAccessibilityElement* item = element;
        if (inheritedSelected || (item.accessibilityTraits & UIAccessibilityTraitSelected)) {
            BHTRecordSelectedTitle(item.accessibilityLabel, forYou, other);
        }
    }
}

static void BHTQueueForYouRefresh(void) {
    if (BHTForYouRefreshQueued) return;
    BHTForYouRefreshQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        BHTForYouRefreshQueued = NO;
        UIViewController* home = BHTForYouHome;
        if (home.isViewLoaded && home.view.window) {
            BHTVisitPrivacySubviews(home.view);
        }
    });
}

static void BHTCheckForYouSelection(BOOL force) {
    if (![NSThread isMainThread] || ![BHTSettings boolForKey:@"hide_identities_for_you"]) return;
    CFTimeInterval now = CACurrentMediaTime();
    if (!force && now - BHTLastForYouScan < 0.10) return;
    BHTLastForYouScan = now;
    NSUInteger budget = 180;
    BOOL forYou = NO, other = NO;
    BHTScanHomeTabs(BHTForYouTabStrip, NO, 0, &budget, &forYou, &other);
    // No selected title (e.g. collapsed navigation bar) is not Following.
    if (forYou == other) return;
    BOOL selected = forYou;
    if (selected == BHTForYouSelected) return;
    BHTForYouSelected = selected;
    // Coalesce refreshes and never recursively relayout inside a view hook.
    BHTQueueForYouRefresh();
}

void BHTRegisterForYouHome(UIViewController* home, UIView* accessory) {
    if (![NSThread isMainThread] || !home) return;
    if (BHTForYouHome != home) {
        BHTForYouHome = home;
        BHTForYouTabStrip = nil;
        BHTForYouSelected = NO;
        BHTLastForYouScan = 0;
    }
    if (accessory && BHTForYouTabStrip != accessory) {
        BHTForYouTabStrip = accessory;
        BHTLastForYouScan = 0;
    }
    BHTCheckForYouSelection(NO);
}

void BHTForYouHomeDidAppear(UIViewController* home) {
    BHTRegisterForYouHome(home, nil);
    if ([BHTSettings boolForKey:@"hide_identities_for_you"]) {
        BHTCheckForYouSelection(YES);
        // The settings screen may have been on top when the switch changed.
        BHTQueueForYouRefresh();
    }
}

// Tab-control updates are observed only inside the known home accessory.
// This complements throttled scans when the user taps a tab or swipes pages.
static void BHTHomeTabSelectionChanged(UIView* control) {
    if (![BHTSettings boolForKey:@"hide_identities_for_you"] ||
        !BHTForYouTabStrip || ![control isDescendantOfView:BHTForYouTabStrip] ||
        BHTTabRefreshQueued) return;
    BHTTabRefreshQueued = YES;
    dispatch_async(dispatch_get_main_queue(), ^{
        BHTTabRefreshQueued = NO;
        BHTCheckForYouSelection(YES);
    });
}

%hook UIControl
- (void)setSelected:(BOOL)selected {
    %orig;
    BHTHomeTabSelectionChanged(self);
}
%end

%hook UISegmentedControl
- (void)setSelectedSegmentIndex:(NSInteger)index {
    %orig;
    BHTHomeTabSelectionChanged(self);
}
%end

static BOOL BHTIsConversationController(UIViewController* controller) {
    Class target = objc_getClass("T1ConversationContainerViewController");
    return target && [controller isKindOfClass:target];
}

static BOOL BHTIsHomeStackTop(UIViewController* top) {
    if (!top) return NO;
    for (UIViewController* current = BHTForYouHome; current; current = current.parentViewController) {
        if (current == top) return YES;
    }
    return NO;
}

static BOOL BHTIsMarkedConversation(UIViewController* controller) {
    return BHTIsConversationController(controller) &&
           objc_getAssociatedObject(controller, &kBHTForYouConversation) != nil;
}

// Record origin BEFORE the push: the home may disappear before detail views
// are created. Only conversation screens inherit the scope, never profiles,
// search, messages or an unrelated navigation stack.
%hook UINavigationController
- (void)pushViewController:(UIViewController*)controller animated:(BOOL)animated {
    if ([BHTSettings boolForKey:@"hide_identities_for_you"] &&
        BHTIsConversationController(controller)) {
        UIViewController* source = self.topViewController;
        BOOL fromHome = BHTIsHomeStackTop(source);
        if (fromHome) BHTCheckForYouSelection(YES);
        BOOL scoped = (fromHome && BHTForYouSelected) || BHTIsMarkedConversation(source);
        objc_setAssociatedObject(controller, &kBHTForYouConversation,
                                 scoped ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
    %orig;
}
%end

void BHTRefreshForYouConversation(UIViewController* controller) {
    if (BHTIsMarkedConversation(controller) && controller.isViewLoaded) {
        BHTVisitPrivacySubviews(controller.view);
    }
}

static BOOL BHTInForYouFeed(UIView* view) {
    if (!view || ![NSThread isMainThread] ||
        ![BHTSettings boolForKey:@"hide_identities_for_you"]) return NO;
    // Conversation descendants have their own scope, independent of the
    // disappearing home tab strip. Stop at unrelated controllers.
    for (UIResponder* responder = view; responder; responder = responder.nextResponder) {
        if (![responder isKindOfClass:UIViewController.class]) continue;
        UIViewController* controller = (UIViewController*)responder;
        if (BHTIsConversationController(controller)) {
            return BHTIsMarkedConversation(controller);
        }
        NSString* cls = NSStringFromClass(controller.class).lowercaseString;
        if ([cls containsString:@"profile"] || [cls containsString:@"search"] ||
            [cls containsString:@"chat"] || [cls containsString:@"settings"] ||
            [cls containsString:@"postinteraction"] || [cls containsString:@"immersive"]) return NO;
        if (controller == BHTForYouHome) break;
    }
    UIViewController* home = BHTForYouHome;
    if (!home.isViewLoaded || !home.view.window ||
        view.window != home.view.window || ![view isDescendantOfView:home.view]) return NO;
    if (home.presentedViewController || home.navigationController.presentedViewController) return NO;
    // Feed cells only: do not affect the home navigation bar or drawer.
    BOOL inFeedCell = NO;
    for (UIView* current = view; current && current != home.view; current = current.superview) {
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class]) {
            inFeedCell = YES;
            break;
        }
    }
    if (!inFeedCell) return NO;

    // Only the active home itself or an explicitly marked conversation
    // may use the scoped preference.
    UIViewController* top = home.navigationController.topViewController;
    if (top) {
        BOOL active = NO;
        for (UIViewController* current = home; current; current = current.parentViewController) {
            if (current == top) { active = YES; break; }
        }
        if (!active) return NO;
    }
    for (UIResponder* current = view; current && current != home; current = current.nextResponder) {
        if ([current isKindOfClass:UIViewController.class]) {
            NSString* name = NSStringFromClass(current.class).lowercaseString;
            if ([name containsString:@"conversation"] || [name containsString:@"profile"] ||
                [name containsString:@"search"] || [name containsString:@"immersive"] ||
                [name containsString:@"postinteraction"] || [name containsString:@"chat"] ||
                [name containsString:@"settings"]) return NO;
        }
    }

    BHTCheckForYouSelection(NO);
    return BHTForYouSelected;
}

static BOOL BHTPrivacyEnabledForView(NSString* key, UIView* view) {
    return [BHTSettings boolForKey:key] || BHTInForYouFeed(view);
}

static char kBHTPrivacyOriginalHidden;
static char kBHTScopedIdentityLabelKey;

// We remember each view's original hidden state so switching a preference
// back off doesn't unhide controls that X had hidden itself.
static void BHTSetPrivacyHidden(UIView* view, BOOL hide) {
    if (!view) return;

    NSNumber* original = objc_getAssociatedObject(view, &kBHTPrivacyOriginalHidden);
    if (hide) {
        if (!original) {
            objc_setAssociatedObject(view, &kBHTPrivacyOriginalHidden,
                                     @(view.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        if (!view.hidden) view.hidden = YES;
    } else if (original) {
        objc_setAssociatedObject(view, &kBHTPrivacyOriginalHidden, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (view.hidden != original.boolValue) view.hidden = original.boolValue;
    }
}

// Track only the labels owned by known author/user views. A native unhide
// after a layout pass must not expose them while the scoped toggle is active.
static void BHTSetIdentityLabelHidden(UIView* view, NSString* key, BOOL hide, BOOL scoped) {
    if (!view) return;
    objc_setAssociatedObject(view, &kBHTScopedIdentityLabelKey,
        scoped ? key : nil, OBJC_ASSOCIATION_COPY_NONATOMIC);
    BHTSetPrivacyHidden(view, hide);
}

BOOL BHTShouldKeepScopedIdentityLabelHidden(UIView* view) {
    NSString* key = objc_getAssociatedObject(view, &kBHTScopedIdentityLabelKey);
    if (!key) return NO;
    return BHTPrivacyEnabledForView(key, view);
}

// Reply-summary chrome is a separate surface from the author row. Keep the
// original text/model and navigation action intact, hiding only its renderer.
static char kBHTReplySummaryCandidate;
static char kBHTReplySummaryAccessibilityCandidate;
static char kBHTReplySummaryManaged;
static char kBHTReplySummaryOriginalHidden;

static BOOL BHTIsReplySummaryText(NSString* text) {
    if (![text isKindOfClass:NSString.class] || text.length < 12 || text.length > 160) return NO;
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![text.lowercaseString hasSuffix:@"replied"]) return NO;
    static NSRegularExpression* pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression
            regularExpressionWithPattern:@"^@?[\\p{L}\\p{N}_][\\p{L}\\p{N}_. '\\u2019-]{0,49}\\s+and\\s+[0-9][0-9,.\\u00a0\\u202f ]*\\s+others?\\s+replied$"
                                 options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return [pattern numberOfMatchesInString:text options:0
                                      range:NSMakeRange(0, text.length)] != 0;
}

static BOOL BHTIsReplySummaryChrome(UIView* view) {
    BOOL chrome = NO;
    for (UIView* current = view; current; current = current.superview) {
        NSString* cls = NSStringFromClass(current.class).lowercaseString;
        // Never hide an actual tweet's body, even if it contains these words.
        if ([cls containsString:@"statusbody"] || [cls containsString:@"tweetbody"] ||
            [cls containsString:@"postbody"] || [cls containsString:@"statuscontent"] ||
            [current isKindOfClass:UITextView.class]) return NO;

        if ([current isKindOfClass:UIButton.class] ||
            [cls containsString:@"socialcontext"] ||
            [cls containsString:@"replysummary"] ||
            [cls containsString:@"repliescontext"] ||
            [cls containsString:@"conversationfooter"] ||
            [cls containsString:@"showmore"] ||
            [cls containsString:@"threadsummary"] ||
            [cls containsString:@"threadfooter"] ||
            [cls containsString:@"replycontext"] ||
            [cls containsString:@"replybutton"] ||
            [cls containsString:@"replied"] ||
            [cls containsString:@"tappable"] ||
            [cls containsString:@"disclosure"] ||
            (current.accessibilityTraits & UIAccessibilityTraitButton)) {
            chrome = YES;
        }
        // Do not classify via a distant container (e.g. the feed or window).
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class] ||
            [current isKindOfClass:UIWindow.class]) break;
    }
    return chrome;
}

static void BHTApplyReplySummaryPrivacy(UIView* view, BOOL hideUsernames) {
    BOOL candidate = objc_getAssociatedObject(view, &kBHTReplySummaryCandidate) != nil ||
                     objc_getAssociatedObject(view, &kBHTReplySummaryAccessibilityCandidate) != nil;
    NSNumber* original = objc_getAssociatedObject(view, &kBHTReplySummaryOriginalHidden);
    if (!candidate && !original) return;

    BOOL shouldHide = candidate && hideUsernames && BHTIsReplySummaryChrome(view);
    if (shouldHide) {
        if (!original) {
            objc_setAssociatedObject(view, &kBHTReplySummaryOriginalHidden,
                                     @(view.hidden), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        objc_setAssociatedObject(view, &kBHTReplySummaryManaged, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (!view.hidden) view.hidden = YES;
    } else if (original) {
        objc_setAssociatedObject(view, &kBHTReplySummaryManaged, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        objc_setAssociatedObject(view, &kBHTReplySummaryOriginalHidden, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        if (view.hidden != original.boolValue) view.hidden = original.boolValue;
    }
}

// Text assignments run when a reused row changes content. Record the match
// even when privacy is off so the existing live-settings refresh can hide it.
void BHTUpdateReplySummaryText(UIView* view, NSString* text) {
    if (!view) return;
    BOOL candidate = BHTIsReplySummaryText(text);
    if (candidate) {
        objc_setAssociatedObject(view, &kBHTReplySummaryCandidate, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else if (objc_getAssociatedObject(view, &kBHTReplySummaryCandidate)) {
        objc_setAssociatedObject(view, &kBHTReplySummaryCandidate, nil,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    } else {
        return;
    }
    BHTApplyReplySummaryPrivacy(view, BHTPrivacyEnabledForView(@"hide_user_usernames", view));
}

// Custom Swift/UIKit button bars may expose the summary only as their
// accessibility label, not a UILabel or TFNAttributedTextModel.
void BHTUpdateReplySummaryAccessibility(UIView* view, NSString* text) {
    if (!view) return;
    BOOL matches = BHTIsReplySummaryText(text);
    if (!matches && !objc_getAssociatedObject(view, &kBHTReplySummaryAccessibilityCandidate)) return;
    objc_setAssociatedObject(view, &kBHTReplySummaryAccessibilityCandidate,
                             matches ? @YES : nil, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BHTApplyReplySummaryPrivacy(view, BHTPrivacyEnabledForView(@"hide_user_usernames", view));
}

static void BHTRefreshReplySummaryRenderer(UIView* view) {
    if ([view isKindOfClass:UIButton.class]) {
        UIButton* button = (UIButton*)view;
        BHTUpdateReplySummaryText(view, button.currentAttributedTitle.string ?: button.currentTitle);
    } else if ([view isKindOfClass:UILabel.class]) {
        UILabel* label = (UILabel*)view;
        BHTUpdateReplySummaryText(view, label.attributedText.string ?: label.text);
    }
    if ([view isKindOfClass:UIControl.class] ||
        (view.accessibilityTraits & UIAccessibilityTraitButton) ||
        objc_getAssociatedObject(view, &kBHTReplySummaryAccessibilityCandidate)) {
        BHTUpdateReplySummaryAccessibility(view, view.accessibilityLabel);
    }
}

void BHTRefreshKnownReplySummary(UIView* view) {
    if (objc_getAssociatedObject(view, &kBHTReplySummaryCandidate) ||
        objc_getAssociatedObject(view, &kBHTReplySummaryAccessibilityCandidate)) {
        BHTApplyReplySummaryPrivacy(view, BHTPrivacyEnabledForView(@"hide_user_usernames", view));
    }
}

%hook UIButton
- (void)setTitle:(NSString*)title forState:(UIControlState)state {
    %orig;
    BHTRefreshReplySummaryRenderer(self);
}
- (void)setAttributedTitle:(NSAttributedString*)title forState:(UIControlState)state {
    %orig;
    BHTRefreshReplySummaryRenderer(self);
}
- (void)layoutSubviews {
    %orig;
    BHTRefreshReplySummaryRenderer(self);
}
%end

BOOL BHTShouldKeepReplySummaryHidden(UIView* view) {
    // The setter guard only applies to a renderer already classified and
    // hidden by this feature, not every label or button in the app.
    return objc_getAssociatedObject(view, &kBHTReplySummaryManaged) != nil &&
           BHTPrivacyEnabledForView(@"hide_user_usernames", view);
}

%hook UILabel
- (void)setText:(NSString*)text {
    %orig;
    BHTUpdateReplySummaryText(self, self.text);
}
- (void)setAttributedText:(NSAttributedString*)text {
    %orig;
    BHTUpdateReplySummaryText(self, self.attributedText.string ?: self.text);
}
%end

static BOOL BHTIsUserAvatarView(UIView* view) {
    NSString* name = NSStringFromClass([view class]);
    // Both UIKit and Swift avatar renderers are used. Match avatar-specific
    // view classes only, rather than UIImageView or every user-supplied image.
    return [name hasSuffix:@"AvatarImageView"] ||
           [name hasSuffix:@"AvatarHeaderView"] ||
           [name hasSuffix:@"DrawerAvatarImageView"] ||
           [name hasSuffix:@"UserFacepileView"];
}

// Called from UIView.setHidden: before UIKit can make an avatar visible.
// Native avatar loading/reuse repeatedly sends setHidden:NO after layout;
// a layoutSubviews-only hook briefly displays the image before hiding it
// again, resulting in persistent flicker. Coerce those unhide attempts to
// YES at the setter boundary while the toggle is enabled.
BOOL BHTShouldKeepAvatarHidden(UIView* view) {
    // This check runs only on attempted unhide calls, not every layout pass.
    if (![BHTSettings boolForKey:@"hide_user_avatars"] &&
        ![BHTSettings boolForKey:@"hide_identities_for_you"]) return NO;
    if (!BHTIsUserAvatarView(view)) return NO;
    BOOL globalHide = [BHTSettings boolForKey:@"hide_user_avatars"];
    if (globalHide) return YES;
    if (!BHTInForYouFeed(view)) return NO;
    // Native setHidden:NO was intercepted before a layout hook could save
    // visibility. Remember the actual native intent for a subsequent tab switch.
    objc_setAssociatedObject(view, &kBHTPrivacyOriginalHidden, @NO,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

void BHTApplyPrivacyToView(UIView* view) {
    if (!view) return;

    // UIView.didMoveToWindow is invoked for every view in X. With all three
    // settings at their defaults we must be a no-op: avoid unnecessary
    // selectors, class introspection, and view mutations during feed loading.
    BOOL hideAvatars = [BHTSettings boolForKey:@"hide_user_avatars"];
    BOOL hideNames = [BHTSettings boolForKey:@"hide_user_names"];
    BOOL hideUsernames = [BHTSettings boolForKey:@"hide_user_usernames"];
    BOOL scopedEnabled = [BHTSettings boolForKey:@"hide_identities_for_you"];
    static BOOL privacyWasEnabled = NO;
    if (!hideAvatars && !hideNames && !hideUsernames && !scopedEnabled && !privacyWasEnabled) {
        return;
    }
    if (hideAvatars || hideNames || hideUsernames || scopedEnabled) {
        privacyWasEnabled = YES;
    }

    BOOL avatar = BHTIsUserAvatarView(view);
    Class statusAuthorClass = objc_getClass("TTAStatusAuthorView");
    Class userViewClass = objc_getClass("T1UserView");
    BOOL authorView = statusAuthorClass && [view isKindOfClass:statusAuthorClass];
    BOOL userView = userViewClass && [view isKindOfClass:userViewClass];
    if (hideUsernames || scopedEnabled ||
        objc_getAssociatedObject(view, &kBHTReplySummaryOriginalHidden)) {
        BHTRefreshReplySummaryRenderer(view);
    }
    BOOL replySummary = objc_getAssociatedObject(view, &kBHTReplySummaryCandidate) != nil ||
                        objc_getAssociatedObject(view, &kBHTReplySummaryAccessibilityCandidate) != nil ||
                        objc_getAssociatedObject(view, &kBHTReplySummaryOriginalHidden) != nil;
    // Scope discovery is limited to identity renderers, not every UIView.
    BOOL scoped = scopedEnabled && (avatar || authorView || userView || replySummary) &&
                  BHTInForYouFeed(view);
    if (scoped) hideAvatars = hideNames = hideUsernames = YES;
    NSString* labelKey = objc_getAssociatedObject(view, &kBHTScopedIdentityLabelKey);
    if (labelKey) {
        BOOL labelScoped = scopedEnabled && BHTInForYouFeed(view);
        BHTSetIdentityLabelHidden(view, labelKey,
            labelScoped || [BHTSettings boolForKey:labelKey], labelScoped);
    }
    if (replySummary) BHTApplyReplySummaryPrivacy(view, hideUsernames);
    if (avatar) BHTSetPrivacyHidden(view, hideAvatars);


    if (authorView) {
        // Some X builds expose different author label selectors. Never invoke
        // one unless this actual instance implements it.
        TTAStatusAuthorView* author = (TTAStatusAuthorView*)view;
        if ([author respondsToSelector:@selector(fullNameLabel)]) {
            BHTSetIdentityLabelHidden(author.fullNameLabel, @"hide_user_names", hideNames, scoped);
        }
        if ([author respondsToSelector:@selector(usernameLabel)]) {
            BHTSetIdentityLabelHidden(author.usernameLabel, @"hide_user_usernames", hideUsernames, scoped);
        }
    }

    if (userView) {
        T1UserView* user = (T1UserView*)view;
        if ([user respondsToSelector:@selector(fullNameLabel)]) {
            BHTSetIdentityLabelHidden(user.fullNameLabel, @"hide_user_names", hideNames, scoped);
        }
        if ([user respondsToSelector:@selector(userNameLabel)]) {
            BHTSetIdentityLabelHidden(user.userNameLabel, @"hide_user_usernames", hideUsernames, scoped);
        }
    }
}

static void BHTVisitPrivacySubviews(UIView* view) {
    if (!view) return;
    BHTApplyPrivacyToView(view);
    // Do not skip hidden subtrees: a previously hidden avatar must be restored.
    for (UIView* child in view.subviews) {
        BHTVisitPrivacySubviews(child);
    }
}

void applyUserPrivacySettings(void) {
    if (![NSThread isMainThread]) {
        dispatch_async(dispatch_get_main_queue(), ^{
            applyUserPrivacySettings();
        });
        return;
    }

    BHTLastForYouScan = 0;
    if (![BHTSettings boolForKey:@"hide_identities_for_you"]) BHTForYouSelected = NO;
    else BHTCheckForYouSelection(YES);

    for (UIWindow* window in UIApplication.sharedApplication.windows) {
        BHTVisitPrivacySubviews(window);
        // Rebuild layout state (including profile-header name/subtitle labels).
        [window setNeedsLayout];
    }
}

// These values are exclusively for the author row's layout. The original
// status model still contains the real name and handle for navigation, sharing,
// accessibility of other UI elements and network requests.
%hook TTAStatusAuthorViewLayoutState

- (NSString*)fullName {
    return [BHTSettings boolForKey:@"hide_user_names"] ? @"" : %orig;
}

- (NSString*)truncatedFullName {
    return [BHTSettings boolForKey:@"hide_user_names"] ? @"" : %orig;
}

- (NSString*)displayUsername {
    return [BHTSettings boolForKey:@"hide_user_usernames"] ? @"" : %orig;
}

- (NSString*)truncatedUsername {
    return [BHTSettings boolForKey:@"hide_user_usernames"] ? @"" : %orig;
}

%end

// Covers author rows in timelines, conversations, quote tweets and immersive
// media, without touching tweet text, timestamps or engagement counters.
%hook TTAStatusAuthorView

- (void)_updateContent {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

- (void)layoutSubviews {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

%end

// User-list/search/followers rows have a different pair of named labels.
%hook T1UserView

- (void)_update {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

- (void)layoutSubviews {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

%end

// Profile summaries build their full-name and @handle labels on demand,
// rather than exposing permanent label properties.
%hook T1ProfileSummaryView

- (void)_t1_updatePropertiesForFullNameLabel:(id)nameLabel
                               subtitleLabel:(id)subtitleLabel
                                  atPosition:(unsigned long long)position {
    %orig;
    if ([nameLabel isKindOfClass:[UIView class]]) {
        BHTSetPrivacyHidden(nameLabel, [BHTSettings boolForKey:@"hide_user_names"]);
    }
    if ([subtitleLabel isKindOfClass:[UIView class]]) {
        BHTSetPrivacyHidden(subtitleLabel, [BHTSettings boolForKey:@"hide_user_usernames"]);
    }
}

%end

// The classic avatar family powers profile photos, account rows and feeds.
%hook TFNAvatarImageView

- (void)layoutSubviews {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

%end

%hook TFNAvatarHeaderView

- (void)layoutSubviews {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

%end

// Direct-message avatars use an independent image view.
%hook T1AvatarImageView

- (void)layoutSubviews {
    %orig;
    BHTApplyPrivacyToView((UIView*)self);
}

%end
