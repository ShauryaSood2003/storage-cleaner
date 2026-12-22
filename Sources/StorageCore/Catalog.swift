import Foundation

public enum Risk: Int, Sendable, CaseIterable {
    case safe      // rebuilt or downloaded again automatically
    case careful   // something is lost, or must be reinstalled by hand
    case viewOnly  // shown for information, the app never deletes it
}

/// Something that must not be running while an item is cleared.
public struct Blocker: Sendable, Hashable {
    public let label: String
    public let pattern: String
    public let bundleID: String?
    public init(_ label: String, _ pattern: String, bundleID: String? = nil) {
        self.label = label; self.pattern = pattern; self.bundleID = bundleID
    }
}

public enum Kind: Sendable, Equatable {
    case paths([String])                          // relative to home, removed whole
    case subfolders(root: String, names: [String]) // only folders with these names, anywhere under root
    case dockerImages
    case simulator(udid: String)
    case dockerVolumes                            // view only
    case look(String)                             // view only, relative to home
}

public struct CleanItem: Sendable, Identifiable {
    public let id: String
    public let name: String
    public let symbol: String
    public let what: String
    public let effect: String
    public let risk: Risk
    public let kind: Kind
    public let blockers: [Blocker]
    public init(id: String, name: String, symbol: String, what: String, effect: String,
                risk: Risk, kind: Kind, blockers: [Blocker] = []) {
        self.id = id; self.name = name; self.symbol = symbol; self.what = what
        self.effect = effect; self.risk = risk; self.kind = kind; self.blockers = blockers
    }
}

public enum Catalog {
    static let xcode = Blocker("Xcode", #"/Xcode[^/]*\.app/Contents/MacOS/Xcode( |$)"#, bundleID: "com.apple.dt.Xcode")
    static let xcodebuild = Blocker("an Xcode build", #"^(\S*/)?(xcodebuild|swift-build|swift-test)( |$)"#)
    static let androidStudio = Blocker("Android Studio", #"/Android Studio[^/]*\.app/Contents/MacOS/"#, bundleID: "com.google.android.studio")

    public static let items: [CleanItem] = [
        CleanItem(id: "npm", name: "npm cache", symbol: "shippingbox",
                  what: "Copies of packages npm has downloaded",
                  effect: "The next npm install downloads packages again.",
                  risk: .safe, kind: .paths([".npm/_cacache"]),
                  blockers: [Blocker("npm", #"^(\S*/)?(npm|npx)( |$)|^(\S*/)?node \S*/(npm|npx|npm-cli\.js|npx-cli\.js)( |$)"#)]),
        CleanItem(id: "chrome", name: "Chrome cache", symbol: "globe",
                  what: "Temporary website files. Not passwords, bookmarks or history",
                  effect: "Websites load a little slower the first time. You stay signed in.",
                  risk: .safe, kind: .subfolders(root: "Library/Caches/Google/Chrome", names: ["Cache", "Code Cache"]),
                  blockers: [Blocker("Google Chrome", #"/Google Chrome\.app/Contents/MacOS/Google Chrome( |$)"#, bundleID: "com.google.Chrome")]),
        CleanItem(id: "brave", name: "Brave cache", symbol: "globe",
                  what: "Temporary website files. Not passwords, bookmarks or history",
                  effect: "Websites load a little slower the first time. You stay signed in.",
                  risk: .safe, kind: .subfolders(root: "Library/Caches/BraveSoftware/Brave-Browser", names: ["Cache", "Code Cache"]),
                  blockers: [Blocker("Brave Browser", #"/Brave Browser\.app/Contents/MacOS/Brave Browser( |$)"#, bundleID: "com.brave.Browser")]),
        CleanItem(id: "deriveddata", name: "Xcode build data", symbol: "hammer",
                  what: "Files Xcode creates while building your apps",
                  effect: "The next build of each app is slower.",
                  risk: .safe, kind: .paths(["Library/Developer/Xcode/DerivedData"]),
                  blockers: [xcode, xcodebuild]),
        CleanItem(id: "bun", name: "Bun cache", symbol: "shippingbox",
                  what: "Copies of packages Bun has downloaded",
                  effect: "The next bun install downloads packages again.",
                  risk: .safe, kind: .paths([".bun/install/cache"]),
                  blockers: [Blocker("Bun", #"^(\S*/)?bunx?( |$)"#)]),
        CleanItem(id: "uv", name: "uv (Python) cache", symbol: "shippingbox",
                  what: "Copies of Python packages uv has downloaded",
                  effect: "The next Python install downloads packages again.",
                  risk: .safe, kind: .paths([".cache/uv"]),
                  blockers: [Blocker("uv", #"^(\S*/)?uvx?( |$)"#)]),
        CleanItem(id: "gradle", name: "Gradle cache", symbol: "hammer",
                  what: "Android and Java build downloads",
                  effect: "The next Android build is slower and needs internet.",
                  risk: .safe, kind: .paths([".gradle/caches"]),
                  blockers: [Blocker("Gradle", #"GradleDaemon|GradleWrapperMain"#), androidStudio]),
        CleanItem(id: "swiftpm", name: "Swift packages cache", symbol: "swift",
                  what: "Copies of Swift packages Xcode has downloaded",
                  effect: "Xcode downloads packages again when needed.",
                  risk: .safe, kind: .paths(["repositories", "artifacts", "manifests"].map { "Library/Caches/org.swift.swiftpm/\($0)" }),
                  blockers: [xcode, xcodebuild]),
        CleanItem(id: "homebrew", name: "Homebrew downloads", symbol: "mug",
                  what: "Installers for tools that are already installed",
                  effect: "Nothing you have installed is removed.",
                  risk: .safe, kind: .paths(["Library/Caches/Homebrew/downloads"]),
                  blockers: [Blocker("Homebrew", #"Homebrew/brew\.(rb|sh)"#)]),

        CleanItem(id: "docker", name: "Docker images", symbol: "cube.box",
                  what: "Images not used by a container, plus build cache",
                  effect: "You will need to rebuild or download images again. Your database volumes are kept.",
                  risk: .careful, kind: .dockerImages),
        CleanItem(id: "testbrowsers", name: "Test browsers", symbol: "testtube.2",
                  what: "Browsers downloaded by Playwright, Cypress and Puppeteer",
                  effect: "Browser tests stop working until you install these again, for example with: npx playwright install",
                  risk: .careful, kind: .paths(["Library/Caches/ms-playwright", "Library/Caches/Cypress", ".cache/puppeteer"])),

        CleanItem(id: "volumes", name: "Docker volumes", symbol: "cylinder.split.1x2",
                  what: "Your local databases. They cannot be downloaded again",
                  effect: "", risk: .viewOnly, kind: .dockerVolumes),
        CleanItem(id: "superwhisper", name: "superwhisper recordings", symbol: "waveform",
                  what: "Your own voice recordings",
                  effect: "", risk: .viewOnly, kind: .look("superwhisper/recordings")),
    ]
}
