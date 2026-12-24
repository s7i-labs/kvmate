import AMTKit
import SwiftUI

/// Shown until there is something to show
private struct Loading: View {
  let model: ComputerModel

  var body: some View {
    if let problem = model.detailsProblem {
      ContentUnavailableView {
        Label("It couldn't be read", systemImage: "exclamationmark.triangle")
      } description: {
        Text(problem)
      } actions: {
        Button("Try Again") { Task { await model.loadDetails() } }
      }
    } else {
      ProgressView("Reading…").frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}

struct HardwareView: View {
  let model: ComputerModel

  var body: some View {
    if let hardware = model.hardware {
      form(hardware)
    } else {
      Loading(model: model)
    }
  }

  private func form(_ hardware: Hardware) -> some View {
    Form {
      Section {
        row("Maker", hardware.maker)
        row("Model", hardware.model)
        row("Serial number", hardware.serialNumber)
        row("System board", hardware.board)
        row("BIOS version", hardware.biosVersion)
        row(
          "BIOS date",
          hardware.biosDate?.formatted(
            Date.FormatStyle(date: .long, time: .omitted, timeZone: .gmt)))
        ForEach(Array(hardware.processors.enumerated()), id: \.offset) { row("Processor", $1) }
      } header: {
        Text("Computer")
      } footer: {
        Text("As the computer reported it when it last started.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      if !hardware.memory.isEmpty {
        Section("Memory") {
          ForEach(Array(hardware.memory.enumerated()), id: \.offset) { index, module in
            part(
              module.slot ?? "Module \(index + 1)",
              [module.bytes.map { $0.formatted(.byteCount(style: .memory)) }, module.kind],
              [module.maker, module.partNumber])
          }
        }
      }
      if !hardware.disks.isEmpty {
        Section("Disks") {
          ForEach(Array(hardware.disks.enumerated()), id: \.offset) { index, disk in
            part(
              disk.model ?? "Disk \(index + 1)",
              [disk.bytes.map { $0.formatted(.byteCount(style: .file)) }],
              [disk.serialNumber.map { "Serial number \($0)" }])
          }
        }
      }
    }
    .formStyle(.grouped)
    .textSelection(.enabled)
  }

  @ViewBuilder private func row(_ title: String, _ value: String?) -> some View {
    if let value { LabeledContent(title, value: value) }
  }

  private func part(_ title: String, _ main: [String?], _ more: [String?]) -> some View {
    let more = more.compactMap(\.self).joined(separator: ", ")
    return LabeledContent {
      Text(main.compactMap(\.self).joined(separator: " "))
    } label: {
      Text(title)
      if !more.isEmpty { Text(more) }
    }
  }
}

struct LogsView: View {
  @Bindable var model: ComputerModel

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Picker("Show", selection: $model.log) {
          Text("Events").tag(ComputerModel.Log.events)
          Text("Security Log").tag(ComputerModel.Log.security)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .fixedSize()
        Spacer()
        Button("Refresh", systemImage: "arrow.clockwise") { Task { await model.loadDetails() } }
          .labelStyle(.iconOnly)
          .help("Read the list again")
      }
      .padding(12)
      switch model.log {
      case .events: EventsView(model: model)
      case .security: SecurityLogView(model: model)
      }
    }
  }
}

struct EventsView: View {
  let model: ComputerModel

  var body: some View {
    if let events = model.events {
      Table(events) {
        TableColumn("Date") { event in
          Text(event.date, format: .dateTime.year().month().day().hour().minute())
        }
        .width(min: 160, ideal: 175)
        TableColumn("Event") { event in
          Label {
            Text(event.text)
          } icon: {
            icon(event.severity)
          }
          .help(event.text)
        }
        .width(min: 170, ideal: 240)
        TableColumn("Part") { Text($0.part ?? "") }.width(min: 80, ideal: 120)
      }
      .overlay {
        if events.isEmpty { ContentUnavailableView("No events", systemImage: "list.bullet") }
      }
    } else {
      Loading(model: model)
    }
  }

  @ViewBuilder private func icon(_ severity: HardwareEvent.Severity) -> some View {
    switch severity {
    case .information:
      Image(systemName: "info.circle").foregroundStyle(.secondary)
        .accessibilityLabel("Information")
    case .warning:
      Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        .accessibilityLabel("Warning")
    case .critical:
      Image(systemName: "xmark.octagon.fill").foregroundStyle(.red).accessibilityLabel("Critical")
    }
  }
}

struct SecurityLogView: View {
  let model: ComputerModel

  var body: some View {
    if let events = model.securityLog {
      Table(events) {
        TableColumn("Date") { event in
          Text(event.date, format: .dateTime.year().month().day().hour().minute())
        }
        .width(min: 150, ideal: 160)
        TableColumn("What happened") { Text($0.text).help($0.text) }.width(min: 130, ideal: 170)
        TableColumn("By") { Text($0.account).help($0.account) }.width(min: 50, ideal: 85)
        TableColumn("From") { Text($0.address ?? "") }.width(min: 60, ideal: 95)
      }
      .overlay {
        if events.isEmpty {
          ContentUnavailableView(
            "Nothing recorded", systemImage: "list.bullet",
            description: Text("Not every AMT keeps this log."))
        }
      }
    } else {
      Loading(model: model)
    }
  }
}

extension ComputerModel.Tab {
  var title: String {
    switch self {
    case .overview: "Overview"
    case .hardware: "Hardware"
    case .logs: "Logs"
    case .amt: "AMT"
    }
  }
}
