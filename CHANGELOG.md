# Changelog - Appwin SDK for iOS

Versions follow [semantic versioning](https://semver.org).

Each Appwin artefact versions independently: a fix here does not move the Android,
Flutter or React Native SDK. All four numbers live in one place, `version.json`
in the monorepo, and the release script derives every manifest and every
cross-artefact pin from it.

## 1.4.1

- Community: a video picked in the composer is compressed before upload. Over 15 MB it is re-encoded to H.264, 720p on its longest side, 30 fps, AAC sound: about 25 MB a minute, so a 4K camera video no longer hits the 75 MB limit. Portrait stays portrait, HDR footage is converted to SDR, and the video is read from a file instead of memory. If compression fails, the original goes up as before. No public API change.

## 1.4.0

**A/B tests: read the variant the dashboard picked for this device.**

- `AppwinCore.experiments.variant(_:)` answers the variant of a test (`"control"`, `"test"`...), and `AppwinCore.experiments.config(_:as:)` decodes its JSON payload into your own `Decodable` type. Both are `async`.
- Values are fetched at `configure`, cached on the device, and frozen for the session: a screen never switches variant while it is shown, and a change made in the dashboard applies at the next launch. The very first launch waits about 1.5 s for the answer, then falls back.
- Offline, on an error or for an unknown key, both answer `nil`: keep your own default (the control). Never a crash.
- The first read of a test in a session records an `experiment_exposure` event `{ key, variant }`, the exposure the dashboard counts its results on (the name is now reserved: `track` refuses it). Every event sent while the device is in a test also carries `$feature/<key> = <variant>`.
- New API only, no breaking change.

## 1.3.1

- Community: under each post, the feed shows one comment, the most liked or else the latest, as in the thread: like it in place, or tap it (or « Reply ») to open the post. Links in posts and comments are styled and open on tap. Against a server without it, the feed looks as before. No public API change.

## 1.3.0

**Community: post from your own screen.**

- `AppwinCommunity.createPost(text:images:groupId:)` publishes a post as the current member from a screen your app draws (an end-of-workout share card, say), without opening the feed. Text is required; up to 10 images, downsized to 1600 px before upload. The post goes through the same moderation as one written in the feed and returns a `CommunityCreatedPost` (`id`, `status`: `published`, `pendingReview` or `removed`). A mounted feed refreshes to show it.

## 1.2.1

- Community: « See more » expands a truncated post in the moderation queue again, so a moderator reads it whole before deciding. Back from a post opened in Notifications, the inbox stays where it was instead of reloading its first page at the top. No public API change.
- The session init sends the App Store account country (StoreKit storefront), so revenue can be split by the country the store reports. Never waits more than 0.5 s for it. No public API change.

## 1.2.0

**Community: the bell opens an inbox.**

- The bell is always there, for every member. Its badge counts unread activity and sanctions, and it opens Notifications: the sanctions to acknowledge at the top, then the activity on the member's posts and comments (comments, replies, likes and votes, grouped: « Marie and 3 others liked your post »), paginated.
- A tap opens the post, or the reply thread for a reply; going back returns to the inbox.
- The tab's badge clears once the notifications are seen in the inbox, no longer when the feed opens. Opening the feed no longer marks sanctions as read: each one waits for its « Got it ».
- Every notification received in real time refreshes the bell.
- Feed photos no longer stay grey after a scroll: a download interrupted by the scroll starts again when the photo comes back on screen, and a real error is retried twice.
- The « on hold » screen reads « Back soon » / « On revient vite » when the API serves no text.
- No public API change.

## 1.1.0

**A paused Grow subscription no longer takes the screens away.**

- `AppwinPause { since, title, message }` is new, read beside the verdict: `AppwinCore.pause(of:)`, `AppwinSupport.pause`, `AppwinCommunity.pause`.
- While the organisation's subscription is paused, `initialize()` stays `.ready` and the Support and Community screens show an « on hold » screen with the text the API serves, in the device language (the SDK's own strings when the text is empty). `AppwinInitResult` gains no case, so a host's `switch` still compiles.
- Inside the SDK a pause counts as « not ready »: no push registration, no watcher, no `identify`, and no post opened from a notification.

## 1.0.1

- Realtime: no more crash in `RealtimeSocket.sendPing` when the connection drops or reconnects while a ping waits for its answer (switching between 4G and Wi-Fi, going to the background). URLSession could answer the same ping twice, and the second answer stopped the app.

## 1.0.0

**Stable release.** The public API is stable from now on and follows semantic versioning: no breaking change before 2.0.0. The symbols deprecated during 0.x keep compiling and working through 1.x.

- Builds with Xcode 26.0 (Swift 6.2): the image viewers of Support and Community no longer fail with `ambiguous use of operator '/'` (the drag fade mixed `CGFloat` and `Double`; Xcode 16 and recent Xcode 26 releases picked one silently).
- Community: a post's detail refreshes in place, without going back to the feed, and the bell updates after a moderation action.

## 0.16.0

**`AppwinCore.track` and consent per purpose.** One call for every product.

- `AppwinCore.track("purchase", props: ["value": 9.99])` is public and is the one way to describe what happened: it reaches Analytics, journeys and the ad networks, according to consent. `AppwinAnalytics.track` and `AppwinNotifications.trackEvent` still work, deprecated, and go through the same stream.
- `AppwinCore.setConsent(.denied, for: .marketing)`: three purposes, `analytics`, `marketing` and `advertising`, granted by default. Without a purpose, `setConsent(state)` sets the three. `.unknown` keeps events on the device until the answer. If no purpose is granted, nothing is sent and the local queue is emptied. Every event is sent once, with the purposes granted at that moment.
- `ConsentState` (`granted`, `denied`, `unknown`) replaces `AnalyticsConsent`, which stays as a deprecated alias. A consent refused in 0.15.0 stays refused on the three purposes.
- `advertising` is a purpose of the event stream only. It is separate from `AppwinAttribution.setAdvertisingConsent`, which stays the only switch for the IDFA / GAID and the ad networks (unchanged).
- A refusal through `AppwinCore.setConsent` also purges the recorded session replay.
- Automatic events, sent by Core without the studio: `app_install`, `app_update`, `app_open`, `app_background`, `session_start` / `session_end`, `screen_view`, `install_referrer` (Android, once), `push_opt_in` and `push_opened`. `app_open`, `app_background`, `push_opt_in` and `push_opened` are reserved names: `track` ignores them with a log.
- `configure` starts the event pipeline and the lifecycle whichever products are installed: an app with only Notifications or Support now gets sessions and automatic events. There is one lifecycle observer, in Core.
- An app that had none of the old install flags (Notifications or Support only, upgraded) and whose device was already known emits `app_update`, not `app_install`. An app that already had Analytics or Attribution emits no `app_install` again.
- `push_opt_in` is now sent once per install, on iOS and Android. A device that was already opted in before the upgrade does not re-send it: journeys on `push_opt_in` won't fire for existing users. A grant through the studio's own permission prompt on an already-known device is not counted.
- `AppwinNotifications.start()` keeps its role (ask for push permission, install the delegate, show in-app messages) but no longer observes the lifecycle nor sends `session_start`. `trackEvent(.appOpen)`, `.appBackground`, `.sessionStart` and `.pushOptIn` now send nothing. `syncOnAppOpen` is deprecated and only fetches.
- No more request to `/api/sdk/notifications/v1/events` from this SDK: events go to `/api/sdk/v1/events`.

**Two things to tell your studios**

- A journey triggered on `session_start` now starts when the customer comes back after 30 minutes away, not on every process launch. Notifications no longer sends its own `session_start` at `start()`: sessions are real ones (30 minutes of inactivity or 24 hours of age), owned by Core.
- A custom `eventName` that does not match `^[a-z][a-z0-9_]{0,63}$` (for example `OnboardingFinished` or `level-complete`) is no longer sent by `trackEvent`: it is dropped, with a log in debug builds only. Rename the event, and the trigger of the journey that listens to it, to a `snake_case` name. Properties are now limited to 20 keys, and string values are cut at 256 characters.
- Calling both `AppwinCore.track("purchase")` and the deprecated `AppwinNotifications.trackEvent(.purchase)` counts the purchase twice: remove the old call. The SDK does not de-duplicate, each call is one event.
