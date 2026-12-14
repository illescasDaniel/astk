# AsyncSharedTestingKit (ASTK)

## What is ASTK?

ASTK is a **shared-process UI testing framework** for iOS. It lets XCUITest suites **launch your app once**, **swap test scenarios at runtime** — without cold-launching between every test case — and drive the UI through an **async Page Object Model** where element accessors use **`XCTWaiter`-based waits** and **`async let`** to resolve multiple elements in parallel instead of blocking sequentially.

### The problem

Classic UI tests call `XCUIApplication.launch()` per test (or per scenario). That is correct, but slow: each launch pays the full startup cost (process creation, SwiftUI tree build, initial network/cache work). A suite of 20 tests can spend most of its time launching, not asserting.

`launchEnvironment` is fixed at launch time. If you need different stub data, feature flags, or navigation starting points per test, the usual workaround is **relaunch with different env vars** — which multiplies the cost.

### What ASTK does instead

ASTK runs the app in **shared-process mode**:

1. **Launch once** with `UITESTING=1` in the launch environment.
2. For each test, **open a DEBUG-only custom URL scheme** (`myapp-uitest://apply?config=…`) carrying a **base64url-encoded JSON** payload.
3. The app **decodes the scenario**, resets navigation, swaps stubs/overrides, and bumps a **session generation** counter.
4. SwiftUI recreates the root subtree (`.id(generation)`) so `@State` ViewModels and `.task` loaders run fresh — as if the app had relaunched.
5. The test **waits for a ready marker** (`uitest-ready-{N}`) before querying elements.

The result: one process, many scenarios, much faster suites — while keeping tests isolated at the UI level.

### Async page objects — faster than blocking XCUITest

Shared-process mode removes **launch** overhead. ASTK's **async page object model** removes **wait** overhead inside each test.

Classic page objects call synchronous `waitForExistence(timeout:)` on every accessor. Each call **blocks the test thread** until the element appears or the timeout expires — even when you need several independent elements on the same screen. Five chips on a details screen means five waits **in sequence**, even though they could be observed at the same time.

ASTK's `ASTKXCTest` product replaces that with **`XCTWaiter`-based async waits**:

| API | What it does |
|-----|--------------|
| `waitForExistenceAsync(timeout:)` | Suspends via `XCTNSPredicateExpectation` + `XCTWaiter.fulfillment` instead of blocking |
| `waitForElementAsync(matching:)` | Resolves an element by accessibility id, async |
| `requireExistenceAsync` / `requireAsync` | Opt-in validation (`.visible()`, `.nonEmptyText()`, `.tappable()`, …) after existence is confirmed |
| `tapOrClick()` | Activates an element with `click()` on macOS and `tap()` elsewhere; on macOS `tap()` may deliver no mouse event to SwiftUI controls |
| `get async throws` page accessors | Every screen property waits asynchronously — no unloaded `XCUIElement` leaks |

Page accessors wait for **existence only**; stronger checks are explicit via `requireAsync`, so tests can tap first and assert absence later (e.g. `.exists(false)` after retry).

**Parallel waits with `async let`** — when several elements on one screen are independent, start every wait at once and await together:

```swift
let row = try await list.gameRow(at: 0)
async let name = row.name
async let thumbnail = row.thumbnail
let (nameElement, thumbnailElement) = try await (name, thumbnail)
async let nameCheck = nameElement.requireAsync(identifier: "game-row-name", checks: [.visible(), .nonEmptyText()], in: list.app)
async let thumbnailCheck = thumbnailElement.requireAsync(identifier: "game-row-thumbnail", checks: [.visible()], in: list.app)
try await (nameCheck, thumbnailCheck)
```

On the [GamesLibrary](https://github.com/illescasDaniel/GamesLibrary) reference app (8 UI tests, iPhone simulator, Sep 2026), switching from sync waits to async + `async let` cut total suite time **70.3s → 60.4s (~14%)**; the metadata-chips test alone dropped **12.4s → 8.1s (~35%)** because five sequential waits became one concurrent batch.

Combined with shared-process mode (one launch for the whole suite), ASTK targets both **inter-test** and **in-test** idle time.

### What ASTK is *not*

- **Not a replacement for XCUITest** — it builds on top of it (page objects, async waits, launch helpers).
- **Not for Release builds** — the deep-link transport, session shell, and URL scheme registration are **DEBUG-only**. Ship them only in Debug configuration (see below).
- **Not parallel-safe** — one app instance per simulator; disable parallel UI tests in your test plan.

---

## Products

ASTK splits into three libraries so **XCTest never links into your app target**:

| Product | Import | Link from | Purpose |
|---------|--------|-----------|---------|
| **ASTK** | `import ASTK` | App kit + UI tests (via other products) | Settings, URL transport, ready marker, session host, protocols |
| **ASTKApp** | `import ASTKApp` | **DEBUG app only** | Session coordinator, optional `UITestSessionView` shell |
| **ASTKXCTest** | `import ASTKXCTest` | UI test target only | Async page objects (`XCTWaiter` waits, `requireAsync`), `SharedProcessLauncher`, `NavigationBarPopper` |

Your app keeps **fixtures, accessibility IDs, and stub use cases** in its own test kit — ASTK stays generic.

---

## Installation

**AsyncSharedTestingKit** is the full Swift package name; the GitHub repo is [**astk**](https://github.com/illescasDaniel/astk).

Add the package in Xcode (**File → Add Package Dependencies**) or in `Package.swift`:

```swift
.package(url: "https://github.com/illescasDaniel/astk", from: "0.1.0")
```

When referencing products from another local package:

```swift
.product(name: "ASTK", package: "AsyncSharedTestingKit")
```

Link **`ASTKApp`** from your DEBUG app target and **`ASTKXCTest`** from your UI test target.

---

## Quick start

### 1. Register a URL scheme — **DEBUG builds only**

Shared-process mode delivers scenarios via a custom URL (`myapp-uitest://apply?config=…`). iOS requires the scheme in **Info.plist** — but **must not ship in Release**: it is a test backdoor that can reconfigure app state at runtime.

**Do not** add `CFBundleURLTypes` to your main Release Info.plist.

Use a **Debug-only plist** and point the Debug build configuration at it:

**`MyApp/Info-Debug.plist`** (Debug configuration only):

```xml
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleURLTypes</key>
	<array>
		<dict>
			<key>CFBundleURLName</key>
			<string>myapp.uitest</string>
			<key>CFBundleURLSchemes</key>
			<array>
				<string>myapp-uitest</string>
			</array>
		</dict>
	</array>
</dict>
</plist>
```

In Xcode build settings for your app target:

| Configuration | `INFOPLIST_FILE` |
|---------------|------------------|
| **Debug** | `MyApp/Info-Debug.plist` (merged with generated keys) |
| **Release** | *(unset — use `GENERATE_INFOPLIST_FILE` only)* |

Also gate **all** ASTK app-side wiring with `#if DEBUG`: session shell, `onOpenURL`, scenario host, and `UITestNavigationResetting` conformance. UI tests already run against the Debug build of the app.

### 2. Define your scenario payload (app + UI tests)

Keep fixtures and screen IDs in your app — ASTK stays generic:

```swift
struct MyUITestConfiguration: Codable {
	var userLoggedIn: Bool
	var seedItems: [String]
}
```

### 3. DEBUG app: scenario host + session shell

```swift
#if DEBUG
import ASTK
import ASTKApp

@MainActor
@Observable
final class MyScenarioHost: UITestScenarioApplying {
	typealias Configuration = MyUITestConfiguration
	private(set) var sessionGeneration = 0

	func apply(_ configuration: MyUITestConfiguration) {
		// Replace stubs / overrides for this scenario
		sessionGeneration += 1
	}
}

let settings = UITestSessionSettings(deepLinkScheme: "myapp-uitest")
// Keep scenarioHost in @State on the test root.
MyRootView()
	.uiTestSession(
		host: scenarioHost,
		navigationResetter: appCoordinator,
		settings: settings
	)
#endif
```

The modifier manages the coordinator, ready marker, root reset, and scenario URLs. Use
`isURLHandlingEnabled` to restrict URL handling to your UI test launch mode. For a host
that only needs to store the latest configuration, use `UITestSessionHost<MyUITestConfiguration>`.
Pass `initialGeneration: 1` when the launcher expects ready marker 1 before it sends
the first scenario and the host has no initial scenario to apply.

Implement `UITestNavigationResetting` on your coordinator to clear `NavigationPath` before each apply.

**Important:** Root ViewModels should live in `@State` on the recreated subtree so `.id(sessionGeneration)` triggers a fresh `.task` load.

### 4. UI tests: launcher + page objects

```swift
import ASTK
import ASTKXCTest

@MainActor
struct HomePage: PageObject {
	let app: XCUIApplication

	var welcomeBanner: XCUIElement {
		get async throws {
			try await app.waitForElementAsync(matching: "home-welcome")
		}
	}
}

let settings = UITestSessionSettings(deepLinkScheme: "myapp-uitest")
let launcher = SharedProcessLauncher<MyUITestConfiguration, HomePage>(
	settings: settings,
	makeRootPage: HomePage.init,
	prepareForApply: { app in
		NavigationBarPopper.popTowardRoot(in: app, rootIdentifiers: ["home-screen"])
	}
)

func testWelcomeVisible() async throws {
	let home = try await launcher.apply(configuration: .init(userLoggedIn: true, seedItems: ["A"]))
	let banner = try await home.welcomeBanner
	try await banner.requireAsync(identifier: "home-welcome", checks: [.visible()], in: home.app)
}
```

Open apply URLs with **`XCUIDevice.shared.system.open(url)`**, not `app.open(url)` — after in-app navigation, `XCUIApplication.open` often fails to deliver the URL. That is the default `urlOpener`, `.system`.

On macOS, pass `urlOpener: .workspace(bundleIdentifier: "<your app's bundle id>")`. The system open waits on the state of every registered app, so one unresponsive background app fails every test with "Unable to update application state promptly for Application …". The workspace opener sends the URL to the running app's own bundle with `NSWorkspace`:

```swift
#if os(macOS)
let opener = ApplyURLOpener.workspace(bundleIdentifier: "com.example.myapp")
#else
let opener = ApplyURLOpener.system
#endif
let launcher = SharedProcessLauncher<MyUITestConfiguration, HomePage>(
	settings: settings,
	makeRootPage: HomePage.init,
	urlOpener: opener
)
```

---

## GamesLibrary example

[GamesLibrary](https://github.com/illescasDaniel/GamesLibrary) is the reference host app.

### DEBUG-only URL scheme

Scheme constant:

```swift
public enum GamesLibraryUITestTransport {
	public static let deepLinkScheme = "gameslibrary-uitest"
}
```

Registered in **`GamesLibrary/Info-Debug.plist`** — linked only from the **Debug** build configuration (`INFOPLIST_FILE = GamesLibrary/Info-Debug.plist`). Release builds omit the scheme entirely.

### Scenario host (mutable stubs + session generation)

```swift
import ASTK
import Observation

@MainActor
@Observable
public final class UITestScenarioHost: UITestScenarioApplying {
	public typealias Configuration = UITestConfiguration
	public private(set) var sessionGeneration = 0

	public let searchGamesUseCase = StubSearchGamesUseCase()
	public let getGameDetailsUseCase = StubGetGameDetailsUseCase()

	public func apply(_ configuration: UITestConfiguration) {
		let stubs = UITestSupport.makeStubTables(from: configuration)
		searchGamesUseCase.apply(responses: stubs.searchResponses)
		getGameDetailsUseCase.apply(responses: stubs.detailsResponses)
		sessionGeneration += 1
	}
}
```

### DEBUG app session shell

```swift
#if DEBUG
import ASTK
import ASTKApp

struct UITestAppContent: View {
	@State private var coordinator: AppCoordinator
	@State private var scenarioHost: UITestScenarioHost

	var body: some View {
		AppRootView(coordinator: coordinator)
			.uiTestSession(
				host: scenarioHost,
				navigationResetter: coordinator,
				settings: UITestSupport.sessionSettings
			)
	}
}
#endif
```

Navigation reset before each apply:

```swift
#if DEBUG
import ASTK

extension AppCoordinator: UITestNavigationResetting {}
#endif
```

### UI test launcher

```swift
@MainActor
enum AppLauncher {
	private static let launcher = SharedProcessLauncher<UITestConfiguration, GamesListPage>(
		settings: UITestSessionSettings(deepLinkScheme: GamesLibraryUITestTransport.deepLinkScheme),
		makeRootPage: GamesListPage.init,
		prepareForApply: { app in
			NavigationBarPopper.popTowardRoot(in: app, rootIdentifiers: [/* root IDs */])
		}
	)

	static func apply(configuration: UITestConfiguration = .default) async throws -> GamesListPage {
		try await launcher.apply(configuration: configuration)
	}
}
```

---

## Async page object helpers

Page accessors should be `get async throws` and wait for **existence only**. Stronger checks are opt-in:

```swift
try await element.requireAsync(
	identifier: "game-row-name",
	checks: [.visible(), .nonEmptyText()],
	in: app
)
```

| `ElementRequirement` | Meaning |
|--------------------|---------|
| `.exists()` / `.exists(false)` | In hierarchy / gone |
| `.visible()` / `.visible(false)` | On screen / off screen |
| `.visible(scroll: true)` | Scroll into view, then on-screen |
| `.tappable()` / `.enabled()` | Hittable / enabled |
| `.nonEmptyText()` | Label or value is non-empty |

Nested row IDs: conform subviews to `NestedPageObject` and query via `root.descendants(matching:)`.

---

## Constraints

- **Serial test plan only** — one app instance per simulator; disable parallel UI tests.
- **DEBUG only** — URL scheme (`Info-Debug.plist`), deep-link handler, session shell, ready marker, and `ASTKApp` linkage must not ship in Release.
- **Legacy path** — launch with `UITEST_CONFIG` JSON in `launchEnvironment` (without `UITESTING=1`) still works for one-shot launches via `UITestProcessInfo.initialConfiguration`.

---

## Package tests

```bash
cd astk && swift test
```

XCUITest wait/scroll behavior is validated by host-app UI tests; ASTK unit tests cover transport, process-info, and session host logic without a simulator host.
