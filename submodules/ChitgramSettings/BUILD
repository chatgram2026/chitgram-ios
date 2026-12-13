load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Chitgram's own screens. On the Novagram base (branch chitgram-nova) the Chitgram Premium page and About so far; the
# rest of the old port's screens come over as their features do.
swift_library(
    name = "ChitgramSettings",
    module_name = "ChitgramSettings",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/ChitgramCore",
        "//submodules/ChitgramVoice",
        "//submodules/ChitgramEngine",
        "//submodules/UndoUI:UndoUI",
        "//submodules/SSignalKit/SwiftSignalKit:SwiftSignalKit",
        "//submodules/AsyncDisplayKit:AsyncDisplayKit",
        "//submodules/Display:Display",
        "//submodules/TelegramPresentationData:TelegramPresentationData",
        "//submodules/TelegramStringFormatting:TelegramStringFormatting",
        "//submodules/TelegramCore:TelegramCore",
        # The Tab bar screen switches the Calls tab with its own Telegram setting.
        "//submodules/TelegramUIPreferences:TelegramUIPreferences",
        "//submodules/LocalizedPeerData:LocalizedPeerData",
        "//submodules/ItemListUI:ItemListUI",
        "//submodules/PresentationDataUtils:PresentationDataUtils",
        "//submodules/AccountContext:AccountContext",
        "//submodules/TelegramUI/Components/EntityKeyboard",
        "//submodules/TelegramUI/Components/EmojiStatusComponent",
        "//submodules/ComponentFlow:ComponentFlow",
        "//submodules/AppBundle:AppBundle",
        "//submodules/TelegramUI/Components/Premium/PremiumStarComponent",
        "//submodules/ConfettiEffect:ConfettiEffect",
        "//submodules/ShareController:ShareController",
        # The neon card: the account's own photo, the save to Photos, the spinner while its video is made.
        "//submodules/AvatarNode:AvatarNode",
        "//submodules/DeviceAccess:DeviceAccess",
        "//submodules/OverlayStatusController:OverlayStatusController",
        # The year recap leaves the names of hidden and locked chats off its cards.
        "//submodules/Novagram/ChatLock:NovagramChatLock",
        "//submodules/Novagram/SecretVault:NovagramSecretVault",
        "//submodules/Novagram/ReviewPromptKit:NovagramReviewPromptCore",
    ],
    visibility = [
        "//visibility:public",
    ],
)
