import SwiftUI

/// Where the person makes key sequences of their own
struct OwnKeysSheet: View {
  @Bindable var keys: OwnKeys
  @State private var selection: KeySequence.ID?
  @Environment(\.dismiss) private var dismiss

  init(keys: OwnKeys) {
    self.keys = keys
    _selection = State(initialValue: keys.all.first?.id)
  }

  /// By ID, since a deleted sequence can be asked for once more while its view goes away
  private var selected: Binding<KeySequence>? {
    guard let first = keys.all.first(where: { $0.id == selection }) else { return nil }
    return Binding(
      get: { keys.all.first { $0.id == first.id } ?? first },
      set: { new in
        if let index = keys.all.firstIndex(where: { $0.id == new.id }) { keys.all[index] = new }
      })
  }

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 0) {
        VStack(spacing: 0) {
          List(keys.all, selection: $selection) { Text($0.title).lineLimit(1) }
          HStack {
            Button("Add Keys", systemImage: "plus", action: add)
            Button("Delete Keys", systemImage: "minus", action: remove).disabled(selected == nil)
            Spacer()
          }
          .labelStyle(.iconOnly)
          .buttonStyle(.borderless)
          .padding(8)
        }
        .frame(width: 190)
        Divider()
        Group {
          if let selected {
            SequenceForm(sequence: selected).id(selected.wrappedValue.id)
          } else {
            ContentUnavailableView {
              Label("No keys yet", systemImage: "keyboard")
            } description: {
              Text("Save keys you press often. They appear in the Keys menu for every computer.")
            } actions: {
              Button("Add Keys", action: add)
            }
          }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
      Divider()
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding(12)
    }
    .frame(width: 680, height: 440)
  }

  private func add() {
    let new = KeySequence()
    keys.all.append(new)
    selection = new.id
  }

  private func remove() {
    guard let index = keys.all.firstIndex(where: { $0.id == selection }) else { return }
    keys.all.remove(at: index)
    selection = keys.all.isEmpty ? nil : keys.all[min(index, keys.all.count - 1)].id
  }
}

private struct SequenceForm: View {
  @Binding var sequence: KeySequence

  var body: some View {
    Form {
      Section {
        TextField("Name", text: $sequence.name, prompt: Text(sequence.title))
      }
      ForEach($sequence.steps) { $step in
        Section {
          StepRows(step: $step)
          if sequence.steps.count > 1 {
            Button("Remove This Step") { sequence.steps.removeAll { $0.id == step.id } }
          }
        }
      }
      Section {
        Button("Add Step") { sequence.steps.append(.init(key: "enter")) }
      } footer: {
        Text("Saved on this Mac without protection, so don't spell out a password.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .formStyle(.grouped)
  }
}

private struct StepRows: View {
  @Binding var step: KeySequence.Step

  private static let pauses = [0.1, 0.25, 0.5, 1, 2, 5]

  var body: some View {
    Picker("Key", selection: $step.key) {
      ForEach(NamedKey.groups.indices, id: \.self) { index in
        Section { ForEach(NamedKey.groups[index]) { Text($0.title).tag($0.id) } }
      }
    }
    LabeledContent("Together with") {
      HStack {
        Toggle("Ctrl", isOn: $step.control)
        Toggle("Alt", isOn: $step.alt)
        Toggle("Shift", isOn: $step.shift)
        Toggle("Windows", isOn: $step.windows)
      }
      .toggleStyle(.checkbox)
    }
    LabeledContent("Press") {
      Stepper(
        step.times == 1 ? "Once" : "\(step.times) times", value: $step.times,
        in: 1...KeySequence.Step.mostTimes)
    }
    Picker(step.times == 1 ? "Then wait" : "Wait after each", selection: $step.pause) {
      ForEach(Self.pauses, id: \.self) { pause in
        Text(pause == 1 ? "1 second" : "\(pause.formatted()) seconds").tag(pause)
      }
    }
  }
}
