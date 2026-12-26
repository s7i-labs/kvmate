import SwiftUI

struct HelpView: View {
  static let window = "help"

  private static let topics: [(title: String, text: String)] = [
    (
      "What you need",
      "A computer with Intel AMT, usually a business model with vPro, connected to a "
        + "network that this Mac can reach. AMT has to be set up on it once."
    ),
    (
      "Set up AMT on the computer",
      """
      With a display and keyboard connected to it. Names and keys differ between makers. Install the newest BIOS from the computer's maker first, because that's how security fixes for AMT arrive.
      1. In its BIOS setup, check that Intel AMT is on.
      2. Restart and open AMT's own menu, called MEBx. The key is often Ctrl-P, or F6 on some HP models.
      3. Sign in. On a new computer the password is admin, and you choose your own next.
      4. In Intel AMT Configuration, turn on KVM under Redirection features.
      5. Under User Consent, choose None if nobody will be there to read you a code.
      6. Under Power Control, choose the line with S4-5, so AMT answers while the computer is off.
      7. Set Network Access State to Network Active, and press F10 to save.
      """
    ),
    (
      "Connect",
      "Enter the computer's address and its AMT password. The user name is admin unless you "
        + "changed it. This isn't the password of the system that runs on the computer."
    ),
    (
      "Find computers",
      "Choose Find Computers in the File menu to look for AMT on the network this Mac is on. It "
        + "asks up to 253 nearby addresses whether they answer on AMT's ports, and sends no "
        + "password. VPNs aren't searched."
    ),
    (
      "Import from MeshCommander",
      "In MeshCommander, save your computers to a file without a password. Then choose Import from "
        + "MeshCommander in the File menu. Names, addresses and user names are added, and passwords "
        + "aren't."
    ),
    (
      "The question about trust",
      "AMT makes its own certificate, so the first connection asks whether to trust it. The app "
        + "remembers your answer and warns you if the certificate changes."
    ),
    (
      "Open a computer",
      "Double-click a saved computer to connect and open its remote screen. Checkup, on its "
        + "Overview page, lists what could keep the remote screen from working."
    ),
    (
      "The code on the display",
      "Some computers want someone in front of them to agree. They show a six-digit code on "
        + "their own display, and you type it here."
    ),
    (
      "Typing",
      "Click the remote screen and type. Shortcuts with Command stay on this Mac. The Keys menu "
        + "has the others, such as Ctrl-Alt-Del. Paste shows you the text and then types it. "
        + "Choose the remote computer's keyboard layout there, or some characters come out wrong. "
        + "While a long text is typed, Stop or Esc ends it."
    ),
    (
      "Your own keys",
      "Add Your Own Keys, at the end of the Keys menu, saves keys under a name. One press can send "
        + "several, or one many times, such as F10 while a computer starts."
    ),
    (
      "More than one display",
      "When the computer has several displays, the Display menu above the remote screen chooses "
        + "which one you see. AMT keeps the choice."
    ),
    (
      "Copy text from the screen",
      "Choose Select Text in the Computer menu, such as for an error message in BIOS setup. The "
        + "picture pauses, and you can drag over its text and copy it. This Mac reads the text itself."
    ),
    (
      "Power",
      "Shut Down and Restart ask the system to stop properly. They appear when AMT offers them. "
        + "The Force actions cut the computer off at once, and unsaved work is lost. Start Once "
        + "From starts it from the network, a disk, Windows Recovery or a disk image a single time, if "
        + "AMT offers that. Wake appears while the computer is asleep."
    ),
    (
      "Start from a disk image",
      "In the Power menu, choose Start Once From, then Disk Image on This Mac, and an .iso file, such as "
        + "an installer or a rescue system. The computer uses it as a CD drive and can't change it. "
        + "It's read over the network and AMT is slow at this, so small images work best, such as "
        + "an installer that downloads the rest itself. Keep KVMate open and this Mac awake until "
        + "it's done. If it doesn't start, Secure Boot may be refusing it."
    ),
    (
      "When the remote screen closes by itself",
      "AMT closes a remote screen that nobody uses, often after 3 minutes. Just watching doesn't "
        + "count as use. You can choose a longer time on the AMT page."
    ),
    (
      "Text console",
      """
      This shows text that the computer sends to its serial port, which AMT carries over the network (Serial over LAN). It's a way in when SSH isn't working, such as after a wrong network setting, and it can show Linux starting up. It stays empty until the system uses that port. On Linux, run these on the computer itself:
      1. Find AMT's port with sudo dmesg | grep ttyS. It's usually ttyS4, on the line with 00:16.3.
      2. Turn on a login there with sudo systemctl enable --now serial-getty@ttyS4, using your port's name.
      3. Press Return in the console.
      To see Linux start up too, add console=tty0 console=ttyS4,115200 to the kernel's options.
      The Power menu of this window can also start BIOS setup as text, if the computer supports it.
      """
    ),
    (
      "Menu bar, notifications and Shortcuts",
      "In Settings you can show KVMate in the menu bar, and be notified when a connected computer "
        + "turns on or off, stops answering, or records a hardware warning. That works while KVMate "
        + "is open and this Mac is awake. In Shortcuts, Spotlight and Siri you can check a computer, "
        + "turn it on, shut it down or open its screen. Changing power always asks you first."
    ),
    (
      "Hardware and events",
      "Hardware lists what the computer reported when it last started. Events are what its BIOS "
        + "and sensors told AMT, such as a failed start or overheating. What is "
        + "reported differs between makers. Times are matched to this Mac's clock."
    ),
    (
      "Security log",
      "On the Logs page. This is AMT's own record of what was done with it, such as sign-ins that failed and "
        + "settings that changed. It's empty if the computer's AMT doesn't keep one."
    ),
    (
      "Danger",
      """
      On the AMT page, and in the Computer menu. This changes AMT itself: its accounts and passwords, network address, Wi-Fi, consent and remote features. A mistake can lock you out until someone resets AMT at the computer, so each change asks you first.
      Save a new password somewhere safe before you change it. The app sends new passwords only over an encrypted connection.
      After a change of address, connect to the computer at the new one.
      """
    ),
    (
      "Do Not Disturb",
      "Turn this on before a BIOS or firmware update. The app then doesn't contact the computer "
        + "at all until you turn it off."
    ),
    (
      "Assistants",
      "In Settings you can let an assistant on this Mac, such as Claude Code, see your "
        + "computers' screens and status. It can only look."
    ),
    (
      "A black screen",
      "Many computers draw nothing when no display is connected. Connect one, or a small plug "
        + "that acts as one. If the display is only asleep, press a key."
    ),
    (
      "Large screens",
      "Some versions of AMT can't send a 4K screen in full color. KVMate then asks for fewer "
        + "colors, so pictures look rougher. For full color, choose a lower resolution on that "
        + "computer."
    ),
    (
      "If it can't connect",
      "Check that System Settings, Privacy & Security, Local Network allows this app. AMT "
        + "answers even when the computer is off, as long as it has power and a network cable. If "
        + "the computer has several network ports, usually only one of them works with AMT."
    ),
  ]

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        ForEach(Self.topics, id: \.title) { topic in
          VStack(alignment: .leading, spacing: 4) {
            Text(topic.title).font(.headline).accessibilityAddTraits(.isHeader)
            Text(topic.text)
          }
        }
      }
      .textSelection(.enabled)
      .padding(24)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}
