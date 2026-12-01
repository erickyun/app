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
static char kBHTForYouConversationOrigin;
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
        if (view.hidden || view.alpha < 0.01) return;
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
    // Scrolling hides or detaches the home header. No selected element is
    // NOT evidence of a tab change. Keep the last unambiguous selection.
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

void BHTHomeTabSelectionDidChange(UIView* view) {
    UIView* strip = BHTForYouTabStrip;
    if (!strip || !view || (view != strip && ![view isDescendantOfView:strip])) return;
    if (![BHTSettings boolForKey:@"hide_identities_for_you"]) return;
    BHTCheckForYouSelection(YES);
    // Native controls may update the two selected flags in separate calls.
    dispatch_async(dispatch_get_main_queue(), ^{ BHTCheckForYouSelection(YES); });
}

%hook UIControl
- (void)setSelected:(BOOL)selected {
    %orig;
    BHTHomeTabSelectionDidChange(self);
}
%end

static BOOL BHTControllerIsHome(UIViewController* controller) {
    UIViewController* home = BHTForYouHome;
    for (UIViewController* current = home; current; current = current.parentViewController) {
        if (current == controller) return YES;
    }
    return NO;
}

static BOOL BHTControllerIsScopedConversation(UIViewController* controller) {
    for (UIViewController* current = controller; current; current = current.parentViewController) {
        if (objc_getAssociatedObject(current, &kBHTForYouConversationOrigin)) return YES;
    }
    return NO;
}

// The two conversation constructors are already hooked in Timeline.x.
// Capture origin before %orig, while the source controller is still active.
BOOL BHTShouldInheritForYouConversation(void) {
    if (![NSThread isMainThread]) return NO;
    UIViewController* home = BHTForYouHome;
    UINavigationController* nav = home.navigationController;
    if (!home || !nav || nav.presentedViewController || home.presentedViewController) return NO;
    UIViewController* top = nav.topViewController;
    if (BHTControllerIsScopedConversation(top)) return YES;
    if (!home.isViewLoaded || !home.view.window || !BHTControllerIsHome(top)) return NO;
    BHTCheckForYouSelection(YES);
    return BHTForYouSelected;
}

void BHTMarkForYouConversation(id controller, BOOL fromForYou) {
    if (controller && fromForYou) {
        objc_setAssociatedObject(controller, &kBHTForYouConversationOrigin, @YES,
                                 OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    }
}

// The actual navigation stack is the fallback for pre-created controllers.
void BHTForYouConversationDidAppear(UIViewController* controller) {
    if (![NSThread isMainThread] ||
        ![BHTSettings boolForKey:@"hide_identities_for_you"]) return;
    UINavigationController* nav = controller.navigationController;
    NSArray<UIViewController*>* stack = nav.viewControllers;
    NSUInteger index = [stack indexOfObjectIdenticalTo:controller];
    if (nav == BHTForYouHome.navigationController &&
        index != NSNotFound && index > 0 &&
        !BHTControllerIsScopedConversation(controller)) {
        UIViewController* source = stack[index - 1];
        if (BHTControllerIsScopedConversation(source)) {
            BHTMarkForYouConversation(controller, YES);
        } else if (BHTControllerIsHome(source)) {
            BHTCheckForYouSelection(YES);
            BHTMarkForYouConversation(controller, BHTForYouSelected);
        }
    }
    if (BHTControllerIsScopedConversation(controller) && controller.isViewLoaded) {
        BHTVisitPrivacySubviews(controller.view);
    }
}

static BOOL BHTInForYouFeed(UIView* view) {
    if (!view || ![NSThread isMainThread] ||
        ![BHTSettings boolForKey:@"hide_identities_for_you"]) return NO;
    UIViewController* home = BHTForYouHome;
    if (!home.isViewLoaded || !view.window) return NO;

    // Detail and reply views inherit the originating For You conversation,
    // not whichever tab happens to be selected later.
    for (UIResponder* current = view; current; current = current.nextResponder) {
        if (![current isKindOfClass:UIViewController.class]) continue;
        UIViewController* controller = (UIViewController*)current;
        NSString* name = NSStringFromClass(controller.class).lowercaseString;
        if ([name containsString:@"profile"] || [name containsString:@"search"] ||
            [name containsString:@"postinteraction"] || [name containsString:@"chat"] ||
            [name containsString:@"settings"]) return NO;
        if (BHTControllerIsScopedConversation(controller)) return YES;
        if ([name containsString:@"conversation"] ||
            [name containsString:@"immersive"]) return NO;
        if (controller == home) break;
    }

    if (!home.view.window || view.window != home.view.window ||
        ![view isDescendantOfView:home.view]) return NO;
    if (home.presentedViewController || home.navigationController.presentedViewController) return NO;
    UIViewController* top = home.navigationController.topViewController;
    if (top && !BHTControllerIsHome(top)) return NO;
    // Only home content, not the header/account drawer. Native URT reply
    // summaries can be sibling chrome rather than UITableViewCell children.
    UIView* strip = BHTForYouTabStrip;
    if (strip && (view == strip || [view isDescendantOfView:strip])) return NO;
    BOOL inFeedContent = NO;
    for (UIView* current = view; current && current != home.view; current = current.superview) {
        NSString* name = NSStringFromClass(current.class).lowercaseString;
        if ([name containsString:@"drawer"] || [name containsString:@"navigationbar"]) return NO;
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class] ||
            [current isKindOfClass:UIScrollView.class] ||
            [name containsString:@"timeline"] || [name containsString:@"status"] ||
            [name containsString:@"replysummary"] || [name containsString:@"socialcontext"]) {
            inFeedContent = YES;
        }
    }
    if (!inFeedContent) return NO;
    BHTCheckForYouSelection(NO);
    return BHTForYouSelected;
}

static BOOL BHTPrivacyEnabledForView(NSString* key, UIView* view) {
    return [BHTSettings boolForKey:key] || BHTInForYouFeed(view);
}

static char kBHTPrivacyOriginalHidden;
static char kBHTScopedAuthorLabel;

BOOL BHTShouldKeepScopedAuthorLabelHidden(UIView* view) {
    if (!objc_getAssociatedObject(view, &kBHTScopedAuthorLabel) ||
        !BHTInForYouFeed(view)) return NO;
    // Keep the native intent so leaving the scoped page restores the label.
    objc_setAssociatedObject(view, &kBHTPrivacyOriginalHidden, @NO,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return YES;
}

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

static void BHTSetScopedAuthorLabel(UIView* label, BOOL hide, BOOL scoped) {
    if (!label) return;
    objc_setAssociatedObject(label, &kBHTScopedAuthorLabel, scoped ? @YES : nil,
                             OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    BHTSetPrivacyHidden(label, hide);
}

// Reply-summary chrome is a separate surface from the author row. Keep the
// original text/model and navigation action intact, hiding only its renderer.
static char kBHTReplySummaryCandidate;
static char kBHTReplySummaryManaged;
static char kBHTReplySummaryOriginalHidden;

static BOOL BHTIsReplySummaryText(NSString* text) {
    if (![text isKindOfClass:NSString.class] || text.length < 15 || text.length > 160) return NO;
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if (![text.lowercaseString hasSuffix:@" replied"]) return NO;
    static NSRegularExpression* pattern;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        pattern = [NSRegularExpression
            regularExpressionWithPattern:@"^@?[A-Za-z0-9_]{1,15} and [0-9][0-9,.\\u00a0\\u202f ]* others? replied$"
                                 options:NSRegularExpressionCaseInsensitive error:nil];
    });
    return [pattern numberOfMatchesInString:text options:0
                                      range:NSMakeRange(0, text.length)] != 0;
}

static BOOL BHTIsReplySummaryChrome(UIView* view) {
    BOOL chrome = NO;
    // Native attributed chrome sometimes has no accessibility button trait.
    // Its exact reply-summary text has already been validated; only allow
    // this fallback in scoped feed/detail content and still reject body views.
    Class attributedTextClass = objc_getClass("TFNAttributedTextView");
    BOOL nativeSummary = attributedTextClass &&
                         [view isKindOfClass:attributedTextClass] &&
                         BHTInForYouFeed(view);
    for (UIView* current = view; current; current = current.superview) {
        NSString* cls = NSStringFromClass(current.class).lowercaseString;
        // Never hide an actual tweet's body, even if it contains these words.
        if ([cls containsString:@"statusbody"] || [cls containsString:@"tweetbody"] ||
            [cls containsString:@"postbody"] ||
            [current isKindOfClass:UITextView.class]) return NO;

        if ([current isKindOfClass:UIButton.class] ||
            [cls containsString:@"socialcontext"] ||
            [cls containsString:@"replysummary"] ||
            [cls containsString:@"repliescontext"] ||
            [cls containsString:@"conversationfooter"] ||
            [cls containsString:@"showmore"] ||
            [cls containsString:@"threadsummary"] ||
            [cls containsString:@"replycontext"] ||
            [cls containsString:@"conversationthread"] ||
            [cls containsString:@"conversationmodule"] ||
            [cls containsString:@"feedbackaction"] ||
            (current.accessibilityTraits & UIAccessibilityTraitButton)) {
            chrome = YES;
        }
        // Do not classify via a distant container (e.g. the feed or window).
        if ([current isKindOfClass:UITableViewCell.class] ||
            [current isKindOfClass:UICollectionViewCell.class] ||
            [current isKindOfClass:UIWindow.class]) break;
    }
    return chrome || nativeSummary;
}

static void BHTApplyReplySummaryPrivacy(UIView* view, BOOL hideUsernames) {
    BOOL candidate = objc_getAssociatedObject(view, &kBHTReplySummaryCandidate) != nil;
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

BOOL BHTShouldKeepReplySummaryHidden(UIView* view) {
    // The setter guard only applies to a renderer already classified and
    // hidden by this feature, not every label or button in the app.
    return objc_getAssociatedObject(view, &kBHTReplySummaryManaged) != nil &&
           BHTPrivacyEnabledForView(@"hide_user_usernames", view);
}

// UIButton can render the reply bar without an independent UILabel setter.
// Track the button itself, preserving its original title and action.
%hook UIButton
- (void)setTitle:(NSString*)title forState:(UIControlState)state {
    %orig;
    if (state == UIControlStateNormal || state == self.state) {
        BHTUpdateReplySummaryText(self, self.currentTitle ?: title);
    }
}
- (void)setAttributedTitle:(NSAttributedString*)title forState:(UIControlState)state {
    %orig;
    if (state == UIControlStateNormal || state == self.state) {
        BHTUpdateReplySummaryText(self, self.currentAttributedTitle.string ?: self.currentTitle);
    }
}
%end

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

    // A Swift/native reply button can set its label before attachment. Read
    // the existing title/accessibility label on the attachment/layout path.
    // Do not inspect arbitrary tweet labels or accessibility text.
    if ([view isKindOfClass:UIButton.class]) {
        UIButton* button = (UIButton*)view;
        NSString* title = button.currentAttributedTitle.string ?: button.currentTitle;
        if (BHTIsReplySummaryText(title)) BHTUpdateReplySummaryText(view, title);
        else if (BHTIsReplySummaryText(button.accessibilityLabel))
            BHTUpdateReplySummaryText(view, button.accessibilityLabel);
    } else if ((view.accessibilityTraits & UIAccessibilityTraitButton) &&
               BHTIsReplySummaryText(view.accessibilityLabel)) {
        BHTUpdateReplySummaryText(view, view.accessibilityLabel);
    } else if ([view isKindOfClass:UILabel.class] &&
               BHTIsReplySummaryText(((UILabel*)view).text)) {
        BHTUpdateReplySummaryText(view, ((UILabel*)view).text);
    }

    BOOL avatar = BHTIsUserAvatarView(view);
    Class statusAuthorClass = objc_getClass("TTAStatusAuthorView");
    Class userViewClass = objc_getClass("T1UserView");
    BOOL authorView = statusAuthorClass && [view isKindOfClass:statusAuthorClass];
    BOOL userView = userViewClass && [view isKindOfClass:userViewClass];
    BOOL replySummary = objc_getAssociatedObject(view, &kBHTReplySummaryCandidate) != nil ||
                        objc_getAssociatedObject(view, &kBHTReplySummaryOriginalHidden) != nil;
    // Scope discovery is limited to identity renderers, not every UIView.
    BOOL scoped = scopedEnabled && (avatar || authorView || userView || replySummary) &&
                  BHTInForYouFeed(view);
    if (scoped) hideAvatars = hideNames = hideUsernames = YES;
    if (replySummary) BHTApplyReplySummaryPrivacy(view, hideUsernames);
    if (avatar) BHTSetPrivacyHidden(view, hideAvatars);


    if (authorView) {
        // Some X builds expose different author label selectors. Never invoke
        // one unless this actual instance implements it.
        TTAStatusAuthorView* author = (TTAStatusAuthorView*)view;
        if ([author respondsToSelector:@selector(fullNameLabel)]) {
            BHTSetScopedAuthorLabel(author.fullNameLabel, hideNames, scoped);
        }
        if ([author respondsToSelector:@selector(usernameLabel)]) {
            BHTSetScopedAuthorLabel(author.usernameLabel, hideUsernames, scoped);
        }
    }

    if (userView) {
        T1UserView* user = (T1UserView*)view;
        if ([user respondsToSelector:@selector(fullNameLabel)]) {
            BHTSetScopedAuthorLabel(user.fullNameLabel, hideNames, scoped);
        }
        if ([user respondsToSelector:@selector(userNameLabel)]) {
            BHTSetScopedAuthorLabel(user.userNameLabel, hideUsernames, scoped);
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
