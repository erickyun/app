//
//  UserPrivacy.x
//  NeoFreeBird
//
//  Display-only privacy controls. Keep the underlying user/status models intact
//  so links, IDs, tap actions and account operations continue working.
//

#import "HookHelpers.h"

// These accessors are present in the app's ObjC UI classes (X 12.3).
@interface TTAStatusAuthorView (BHTUserPrivacyLabels)
@property (nonatomic, readonly) UILabel* fullNameLabel;
@property (nonatomic, readonly) UILabel* usernameLabel;
@end

@interface T1UserView : UIView
@property (nonatomic, readonly) UILabel* fullNameLabel;
@property (nonatomic, readonly) UILabel* userNameLabel;
@end

static char kBHTPrivacyOriginalHidden;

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

// Reply-summary chrome is a separate surface from the author row. Keep the
// original text/model and navigation action intact, hiding only its renderer.
static char kBHTReplySummaryCandidate;
static char kBHTReplySummaryManaged;
static char kBHTReplySummaryOriginalHidden;

static BOOL BHTIsReplySummaryText(NSString* text) {
    if (![text isKindOfClass:NSString.class] || text.length < 15 ||
        text.length > 160 || ![text hasSuffix:@" replied"]) return NO;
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
    BHTApplyReplySummaryPrivacy(view, [BHTSettings boolForKey:@"hide_user_usernames"]);
}

BOOL BHTShouldKeepReplySummaryHidden(UIView* view) {
    // The setter guard only applies to a renderer already classified and
    // hidden by this feature, not every label or button in the app.
    return objc_getAssociatedObject(view, &kBHTReplySummaryManaged) != nil &&
           [BHTSettings boolForKey:@"hide_user_usernames"];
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
    if (![BHTSettings boolForKey:@"hide_user_avatars"]) return NO;
    return BHTIsUserAvatarView(view);
}

void BHTApplyPrivacyToView(UIView* view) {
    if (!view) return;

    // UIView.didMoveToWindow is invoked for every view in X. With all three
    // settings at their defaults we must be a no-op: avoid unnecessary
    // selectors, class introspection, and view mutations during feed loading.
    BOOL hideAvatars = [BHTSettings boolForKey:@"hide_user_avatars"];
    BOOL hideNames = [BHTSettings boolForKey:@"hide_user_names"];
    BOOL hideUsernames = [BHTSettings boolForKey:@"hide_user_usernames"];
    static BOOL privacyWasEnabled = NO;
    if (!hideAvatars && !hideNames && !hideUsernames && !privacyWasEnabled) {
        return;
    }
    if (hideAvatars || hideNames || hideUsernames) {
        privacyWasEnabled = YES;
    }

    BHTApplyReplySummaryPrivacy(view, hideUsernames);

    if (BHTIsUserAvatarView(view)) {
        BHTSetPrivacyHidden(view, hideAvatars);
    }

    Class statusAuthorClass = objc_getClass("TTAStatusAuthorView");
    if (statusAuthorClass && [view isKindOfClass:statusAuthorClass]) {
        // Some X builds expose different author label selectors. Never invoke
        // one unless this actual instance implements it.
        TTAStatusAuthorView* author = (TTAStatusAuthorView*)view;
        if ([author respondsToSelector:@selector(fullNameLabel)]) {
            BHTSetPrivacyHidden(author.fullNameLabel, hideNames);
        }
        if ([author respondsToSelector:@selector(usernameLabel)]) {
            BHTSetPrivacyHidden(author.usernameLabel, hideUsernames);
        }
    }

    Class userViewClass = objc_getClass("T1UserView");
    if (userViewClass && [view isKindOfClass:userViewClass]) {
        T1UserView* user = (T1UserView*)view;
        if ([user respondsToSelector:@selector(fullNameLabel)]) {
            BHTSetPrivacyHidden(user.fullNameLabel, hideNames);
        }
        if ([user respondsToSelector:@selector(userNameLabel)]) {
            BHTSetPrivacyHidden(user.userNameLabel, hideUsernames);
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
