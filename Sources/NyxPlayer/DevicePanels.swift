import SwiftUI

struct DevicePanel: View {
    @Binding var device: DevicePreferences
    @Binding var identifier: String
    let perform: SettingsHandler
    @State private var reveal = false

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SettingRow("裝置名稱", .name) {
                TextField("裝置名稱", text: $device.name)
            }
            SettingRow("手機型號", .model) {
                HStack(spacing: 9) {
                    ForEach(DevicePreferences.ModelSource.allCases, id: \.self) { mode in
                        RadioChoice(mode.rawValue, mode, selection: $device.source)
                    }
                }
            }
            SettingBox(height: 106) {
                if device.source == .preset {
                    HStack {
                        Text("手機品牌：")
                        Text(device.brand).foregroundStyle(Color.secondaryLabel)
                    }.frame(height: 21)
                    HStack {
                        Text("手機型號：")
                        SettingPicker("預設手機型號", Binding(get: { device.handset },
                            set: { device.presetCode = $0.code }), Handset.presets) { $0.name }
                    }.frame(height: 21)
                    HStack {
                        Text("入網型號：")
                        Text(device.code).foregroundStyle(Color.secondaryLabel)
                    }.frame(height: 21)
                } else {
                    modelField("手機品牌", $device.customBrand)
                    modelField("手機型號", $device.customModel)
                    modelField("入網型號", $device.customCode)
                }
            }.padding(.leading, 140)
            SettingNote("型號用於裝置名稱與匯出，不改寫 Play 映像的系統型號。")
                .padding(.leading, 140)
            SettingRow("IMEI 編碼", .imei) {
                HStack(spacing: 3) {
                    if reveal {
                        TextField("輸入 15 位數字", text: $identifier).accessibilityLabel("IMEI 編碼")
                    } else {
                        SecureField("輸入 15 位數字", text: $identifier).accessibilityLabel("IMEI 編碼")
                    }
                    SymbolButton(reveal ? "eye.slash" : "eye", reveal ? "隱藏 IMEI" : "顯示 IMEI", size: 12, width: 20) {
                        reveal.toggle()
                    }
                    SymbolButton("arrow.clockwise", "重新產生測試 IMEI", size: 12, width: 20) {
                        perform(.regenerateIMEI)
                    }
                }
            }
            SettingRow("手機號碼", .phone) {
                TextField("選填，請使用測試號碼", text: $device.phone)
                    .help("下次啟動傳給 Android 模擬器，不會匯出，也無法接收真實簡訊。")
            }
            SettingRow("GPU 型號", .gpu) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 12) {
                        SettingPicker("GPU 型號", $device.gpu, DevicePreferences.GPU.allCases) {
                            $0.rawValue
                        }.frame(width: 98)
                        if device.gpu == .medium {
                            Text(device.gpuLabel).foregroundStyle(Color.secondaryLabel)
                        } else {
                            TextField("GPU 型號", text: $device.customGPU)
                        }
                    }
                    SettingNote("僅供匯出。實際渲染器請看右上角「系統資訊」。")
                }
            }
        }
        .padding(.top, 14)
        .textFieldStyle(SettingFieldStyle())
    }

    private func modelField(_ label: String, _ text: Binding<String>) -> some View {
        HStack {
            Text(label + "：")
            TextField(label, text: text)
        }.frame(height: 21)
    }
}

struct DisplayPanel: View {
    @Binding var display: DisplayPreferences
    let perform: SettingsHandler

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            SettingRow("螢幕尺寸", display.selection == .defaultTablet ? .screen : .otherScreens) {
                HStack(spacing: 8) {
                    ForEach(DisplayPreferences.Kind.allCases, id: \.self) { kind in
                        RadioChoice(kind.rawValue, kind, selection: $display.kind, symbol: kind.symbol)
                    }
                }
            }
            SettingBox(height: 142) {
                switch display.kind {
                case .tablet: presets(ScreenSpec.tablets, selection: $display.tablet)
                case .phone: presets(ScreenSpec.phones, selection: $display.phone)
                case .custom:
                    customField("寬度", $display.custom.width, "px")
                    customField("高度", $display.custom.height, "px")
                    customField("密度", $display.custom.dpi, "DPI")
                }
            }.padding(.leading, 140)
            SettingToggle(title: "幀率顯示", feature: .showFPS, value: $display.showFPS)
            SettingToggle(title: "視窗自動旋轉", feature: .autoRotate, value: $display.autoRotate)
            SettingRow("高畫質適配", .enhancedGraphics) {
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("開啟", isOn: $display.enhancedGraphics).toggleStyle(.checkbox)
                        .accessibilityLabel("高畫質適配").frame(height: 22)
                    SettingNote("開啟後以原解析度傳輸。一般模式最長邊 1600 px、最高 60 FPS，減少 Mac 負載。")
                    Button("點此看教學和適配遊戲") { perform(.showGraphicsGuide) }
                        .buttonStyle(.link).font(.system(size: 11))
                        .help("查看 GPU、解析度、幀率與相容性建議")
                }
            }
        }.padding(.top, 25)
    }

    private func presets(_ list: [ScreenSpec], selection: Binding<ScreenSpec>) -> some View {
        ForEach(list, id: \.self) { preset in
            RadioChoice(preset.dimensions, preset, selection: selection, detail: "\(preset.dpi) DPI")
        }
    }

    private func customField(_ name: String, _ value: Binding<Int>, _ unit: String) -> some View {
        HStack(spacing: 8) {
            Text(name + "：").frame(width: 60, alignment: .trailing)
            TextField(name, text: Binding(
                get: { value.wrappedValue == 0 ? "" : String(value.wrappedValue) },
                set: { raw in value.wrappedValue = Int(raw) ?? 0 }
            )).textFieldStyle(SettingFieldStyle()).frame(width: 102)
            Text(unit).foregroundStyle(.secondary)
        }
    }
}

struct PerformancePanel: View {
    @Binding var draft: PlayerSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            SettingRow("效能配置", .resources) {
                SettingPicker("效能配置", Binding(get: { draft.performance.level },
                                              set: { draft.selectLevel($0) }),
                              PerformancePreferences.Level.allCases) { $0.rawValue }.frame(width: 98)
            }
            SettingBox(height: 72) {
                amount("處理器", $draft.profile.cores, [2, 4, 6, 8], "核")
                amount("運行記憶體", $draft.profile.memoryGB, [4, 6, 8], "GB")
            }.padding(.leading, 140)
            SettingToggle(title: "GPU 快速運算", feature: .fastGPU, value: $draft.performance.fastGPU,
                          note: "啟用 Apple Silicon 硬體 GPU 大幅降低 CPU 負載。關閉則切回軟體相容模式。")
            if draft.performance.fastGPU {
                SettingRow("渲染後端", .fastGPU) {
                    VStack(alignment: .leading, spacing: 4) {
                        SettingPicker("渲染後端", $draft.performance.gpuBackend,
                                      PerformancePreferences.GPUBackend.allCases) { $0.rawValue }
                            .frame(width: 248)
                        SettingNote("預設「Metal + MoltenVK」。Google 登入頁若異常，可暫切「ANGLE + MoltenVK」。")
                    }
                }
            }
            SettingRow("幀率上限", .refreshRate) {
                SettingPicker("幀率上限", $draft.profile.refreshRate, [30, 60, 90, 120]) { rate in
                    rate == 120 ? "最高（120 幀）" : "\(rate) 幀"
                }.frame(width: 128)
                    .help("預設 60 幀。一般模式客體更新率上限對齊 60 幀；90/120 幀需同時開啟高畫質適配。")
            }
            SettingToggle(title: "後台自動降幀", feature: .throttleInBackground,
                          value: $draft.performance.throttleInBackground,
                          note: "視窗失焦但可見時降至 5 FPS；最小化、隱藏或完全遮蔽時暫停串流（0 FPS），回到前景即時恢復。")
            SettingToggle(title: "最小化時靜音", feature: .muteWhenMinimized,
                          value: $draft.performance.muteWhenMinimized,
                          note: "縮到 Dock 時將 Android 媒體音量設為零，還原時保留手動變更。")
            SettingToggle(title: "快速啟動", feature: .quickBoot, value: $draft.performance.quickBoot,
                          note: "關機時儲存快照（Snapshot），需額外磁碟空間。規格變更或異常關機後會冷開機。")
            SettingNote(draft.display.enhancedGraphics
                        ? "高畫質模式使用原解析度。實際幀率取決於遊戲與 Mac。"
                        : "一般模式傳輸上限為 60 FPS。更高幀率請至「顯示」開啟高畫質適配。")
                .padding(.leading, 140)
        }.padding(.top, 26)
    }

    private func amount(_ title: String, _ selection: Binding<Int>, _ values: [Int], _ unit: String) -> some View {
        HStack(spacing: 9) {
            Text(title + "：").foregroundStyle(.white).frame(width: 79, alignment: .trailing)
            if draft.performance.level == .balanced {
                Text("\(selection.wrappedValue) \(unit)").foregroundStyle(Color.secondaryLabel)
            } else {
                SettingPicker(title, selection, values) { "\($0) \(unit)" }.frame(width: 102)
            }
        }.frame(height: 21)
    }
}
