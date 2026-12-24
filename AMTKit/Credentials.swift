/// Who signs in. Printing it never shows the password.
public struct Credentials: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  public let username: String
  let password: String

  public init(username: String, password: String) {
    self.username = username
    self.password = password
  }

  public var description: String { "Credentials(\(username))" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: ["username": username]) }
}
