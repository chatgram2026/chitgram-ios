load("@build_bazel_rules_swift//swift:swift.bzl", "swift_library")

# Android's "Yangi yil bezagi" (org/fenixuz/snow): the hat on the chat list's title and Telegram-Android's snow, from
# 1 December to 14 January. UIKit only, so the chat list's title views may use it.
swift_library(
    name = "ChitgramNewYear",
    module_name = "ChitgramNewYear",
    srcs = glob([
        "Sources/**/*.swift",
    ]),
    copts = [
        "-warnings-as-errors",
    ],
    deps = [
        "//submodules/AppBundle:AppBundle",
        "//submodules/ChitgramCore",
    ],
    visibility = [
        "//visibility:public",
    ],
)
