THEOS_PACKAGE_SCHEME = roothide
ARCHS = arm64 arm64e
TARGET := iphone:clang:16.5:15.0
INSTALL_TARGET_PROCESSES = SpringBoard

include $(THEOS)/makefiles/common.mk

TWEAK_NAME = ShopeeHunterRootHide

ShopeeHunterRootHide_FILES = Tweak.xm
ShopeeHunterRootHide_CFLAGS = -fobjc-arc -Wno-deprecated-declarations
ShopeeHunterRootHide_CCFLAGS = -std=c++17
ShopeeHunterRootHide_FRAMEWORKS = UIKit Foundation AudioToolbox QuartzCore

include $(THEOS_MAKE_PATH)/tweak.mk
