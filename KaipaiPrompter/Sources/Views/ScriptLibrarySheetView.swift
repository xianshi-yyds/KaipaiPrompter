import SwiftUI
import UIKit

/// 口播文稿管理与快速编辑页（支持一键粘贴剪贴板、新建、修改、字数与预计口播时长提示）
public struct ScriptLibrarySheetView: View {
    @ObservedObject public var scriptStore: ScriptStore
    public var onSelectAndApply: (PrompterScript) -> Void

    @Environment(\.dismiss) private var dismiss

    @State private var editingTitle: String = ""
    @State private var editingContent: String = ""
    @State private var pasteFeedbackText: String? = nil

    public init(
        scriptStore: ScriptStore,
        onSelectAndApply: @escaping (PrompterScript) -> Void
    ) {
        self.scriptStore = scriptStore
        self.onSelectAndApply = onSelectAndApply
    }

    public var body: some View {
        NavigationView {
            VStack(spacing: 0) {
                // 顶部文稿横向切换栏 + 一键粘贴新建
                scriptHorizontalSelector

                Divider()

                // 当前文稿标题与正文编辑区
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        TextField("输入口播稿标题...", text: $editingTitle)
                            .font(.system(size: 17, weight: .bold))

                        Spacer()

                        let charCount = editingContent.filter { !$0.isWhitespace && !$0.isNewline }.count
                        let estSec = max(5, Int((Double(charCount) / 220.0) * 60.0))
                        Text("\(charCount)字 · 约\(estSec / 60)分\(String(format: "%02d", estSec % 60))秒")
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.secondary)
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 12)

                    if let feedback = pasteFeedbackText {
                        Text(feedback)
                            .font(.system(size: 12, weight: .medium))
                            .foregroundColor(.blue)
                            .padding(.horizontal, 16)
                    }

                    TextEditor(text: $editingContent)
                        .font(.system(size: 16))
                        .padding(.horizontal, 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                // 底部操作栏
                HStack(spacing: 12) {
                    Button {
                        pasteFromClipboard()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "doc.on.clipboard")
                            Text("粘贴剪贴板")
                        }
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.primary)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(UIColor.secondarySystemBackground))
                        )
                    }

                    Button {
                        saveAndApplyCurrent()
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "checkmark.circle.fill")
                            Text("应用到悬浮提词框")
                        }
                        .font(.system(size: 15, weight: .bold))
                        .foregroundColor(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 13)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(Color(red: 0.22, green: 0.43, blue: 0.98))
                        )
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(Color(UIColor.systemBackground))
            }
            .navigationTitle("口播台词库")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("关闭") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    HStack(spacing: 14) {
                        if scriptStore.scripts.count > 1 {
                            Button(role: .destructive) {
                                let idToDelete = scriptStore.selectedScriptID
                                scriptStore.deleteScript(id: idToDelete)
                                syncEditorWithCurrentScript()
                            } label: {
                                Image(systemName: "trash")
                                    .foregroundColor(.red)
                            }
                        }

                        Button {
                            saveEditsQuietly()
                            let created = scriptStore.createScript(
                                title: "新建口播稿",
                                content: "在这里输入或粘贴你的口播台词，开口朗读时提词框将自动随语速平滑滚动。"
                            )
                            editingTitle = created.title
                            editingContent = created.content
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "plus.circle.fill")
                                Text("新建")
                            }
                        }
                    }
                }
            }
            .onAppear {
                syncEditorWithCurrentScript()
            }
        }
    }

    private var scriptHorizontalSelector: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(scriptStore.scripts) { item in
                    let isSelected = (item.id == scriptStore.selectedScriptID)
                    Button {
                        saveEditsQuietly()
                        scriptStore.select(item)
                        syncEditorWithCurrentScript()
                    } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(item.title)
                                .font(.system(size: 13, weight: .semibold))
                                .foregroundColor(isSelected ? .white : .primary)
                                .lineLimit(1)

                            Text("\(item.characterCount)字 · \(item.estimatedDurationText)")
                                .font(.system(size: 11))
                                .foregroundColor(isSelected ? .white.opacity(0.82) : .secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(width: 145, alignment: .leading)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(
                                    isSelected
                                        ? Color(red: 0.22, green: 0.43, blue: 0.98)
                                        : Color(UIColor.secondarySystemBackground)
                                )
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
        }
    }

    private func syncEditorWithCurrentScript() {
        let current = scriptStore.currentScript
        editingTitle = current.title
        editingContent = current.content
    }

    private func saveEditsQuietly() {
        let trimmed = editingContent.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        scriptStore.updateScript(
            id: scriptStore.selectedScriptID,
            title: editingTitle,
            content: editingContent
        )
    }

    private func pasteFromClipboard() {
        if let pasted = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines),
           !pasted.isEmpty {
            editingContent = pasted
            if editingTitle.isEmpty || editingTitle.contains("示例") || editingTitle == "新建口播稿" {
                editingTitle = ScriptStore.inferTitle(from: pasted)
            }
            pasteFeedbackText = "已从剪贴板导入 \(pasted.count) 字"
        } else {
            pasteFeedbackText = "剪贴板为空，请先复制口播文案"
        }
    }

    private func saveAndApplyCurrent() {
        saveEditsQuietly()
        let updated = scriptStore.currentScript
        onSelectAndApply(updated)
        dismiss()
    }
}
