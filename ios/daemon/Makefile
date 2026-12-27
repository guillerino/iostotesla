TARGET := iphone:clang:latest:15.0
ARCHS = arm64
THEOS_PACKAGE_SCHEME = roothide

include $(THEOS)/makefiles/common.mk

TOOL_NAME = iphonetd
iphonetd_FILES = iphonetd.m
iphonetd_CFLAGS = -fobjc-arc -Wall -O2
iphonetd_FRAMEWORKS = Foundation CoreGraphics IOKit
iphonetd_CODESIGN_FLAGS = -Sentitlements.plist

include $(THEOS_MAKE_PATH)/tool.mk
