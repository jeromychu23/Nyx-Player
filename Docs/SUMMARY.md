# Documentation Summary

Nyx Player 是 macOS 的 Android 裝置管理器。SwiftUI／AppKit 負責設定和視窗，Go Bridge 連接本機 Android Emulator，Android 桌面由 Nyx Launcher 提供。

## Agent Context Guide

先讀 `Docs/SUMMARY.md`，再依工作選取相關文件。實作慣例優先參考 Code Standard；文件若與程式或使用者需求衝突，先詢問再做大範圍變更。

## Architecture

| 文件 | 說明 |
| --- | --- |
| [設定資料流](architecture/settings-flow.md) | 草稿、鑰匙圈、執行計畫與離線整理 |

## Codebase

| 文件 | 說明 |
| --- | --- |
| [設定程式位置](codebase/settings-modules.md) | UI、模型、執行階段與測試入口 |

## Code Standard

| 文件 | 說明 |
| --- | --- |
| [修改設定的驗證規則](code-standard/settings-checks.md) | 狀態同步、輸入驗證與隔離測試 |

## Project PDR

| 文件 | 說明 |
| --- | --- |
| [裝置與資料界線](project-pdr/device-data.md) | 真實系統型號、私人資料及空間管理 |

## Other

| 文件 | 說明 |
| --- | --- |
| [設定狀態](Settings-Status.md) | 六頁功能狀態及教學預覽 |
| [驗證紀錄](Verification.md) | 測試方法、結果與限制 |
| [介面參考](Settings-Reference.md) | MuMu 參考圖的原始規格，不是目前預設 |
| [REA 觀察紀錄](REA.md) | 參考來源及差異 |
| [使用與建置](../README.md) | 環境、操作及排錯 |
| [執行計畫](../Plan.md) | 各階段目標與驗收進度 |
