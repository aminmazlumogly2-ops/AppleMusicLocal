#!/usr/bin/env python3
"""Профиль FullWithWidgets: из project.yml (SingleAppID) собирает project.full.yml
с виджетным расширением (WidgetKit + Live Activities) и макросом FULL_WIDGETS.
Опционально проверяет ключ ALTAppGroups в Info.plist расширения/приложения:
отсутствует или nil — откатываемся к работе без App Group (виджет остаётся
статическим по deep-link, приложение ничего не форсит)."""
import pathlib, sys

root = pathlib.Path(__file__).resolve().parent.parent
src = root / "project.yml"
dst = root / "project.full.yml"
text = src.read_text(encoding="utf-8")

if "MusicWidget" in text:
    print("already full")
    sys.exit(0)

# макрос для приложения
text = text.replace(
    '        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon\n',
    '        ASSETCATALOG_COMPILER_APPICON_NAME: AppIcon\n        SWIFT_ACTIVE_COMPILATION_CONDITIONS: FULL_WIDGETS\n')

# зависимость приложения от виджета
text = text.replace(
    '    resources:\n      - path: Sources/Assets.xcassets\n        type: folder\n',
    '    resources:\n      - path: Sources/Assets.xcassets\n        type: folder\n    dependencies:\n      - target: MusicWidget\n        embed: true\n')

widget_target = '''
  MusicWidget:
    type: app-extension
    platform: iOS
    sources:
      - path: Widgets/MusicWidget.swift
      - path: Widgets/Info.plist
        type: file
    settings:
      base:
        INFOPLIST_FILE: Widgets/Info.plist
        PRODUCT_BUNDLE_IDENTIFIER: com.muzyka.player.widgets
        PRODUCT_NAME: Музыка-виджет
        MARKETING_VERSION: "1.0.0"
        CURRENT_PROJECT_VERSION: "1"
        SWIFT_VERSION: "5.0"
        IPHONEOS_DEPLOYMENT_TARGET: "18.0"
        CODE_SIGNING_ALLOWED: "NO"
        CODE_SIGNING_REQUIRED: "NO"
        CODE_SIGNING_IDENTITY: ""
        GENERATE_INFOPLIST_FILE: "NO"
'''
text = text.rstrip() + "\n" + widget_target
dst.write_text(text, encoding="utf-8")

# Безопасная проверка ALTAppGroups (без force-unwrap): если ключа нет — просто предупреждение.
info = (root / "Sources" / "Info.plist").read_text(encoding="utf-8")
if "ALTAppGroups" not in info:
    print("WARN: ALTAppGroups не найден в Info.plist — FullWithWidgets работает без App Group (fallback).")
print("wrote", dst)
