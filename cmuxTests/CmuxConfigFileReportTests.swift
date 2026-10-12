// cmux-rbf (#cm-119.2): the lines and the text of the `reload_config` answer. Text in, text out.
import Testing

#if canImport(cmux_DEV)
@testable import cmux_DEV
#elseif canImport(cmux)
@testable import cmux
#endif

@Suite
struct CmuxConfigFileReportTests {
    @Test(arguments: nameRows)
    fileprivate func aReadersNameFindsItsLine(row: NameRow) {
        let lines = CmuxConfigSettingLines(row.text)

        #expect(lines.nearestLine(lines.place(named: row.name)) == row.line)
        #expect(lines.holds(row.name) == row.holds)
    }

    @Test(arguments: ["\n", "\r\n", "\r"])
    func everyLineIsRight(lineEnding: String) {
        let lines = CmuxConfigSettingLines(commented.split(separator: "\n", omittingEmptySubsequences: false)
            .joined(separator: lineEnding))

        #expect(lines.walked)
        #expect(lines.repeats == [])
        #expect(lines.line == [
            "$.app": 5,
            "$.app.appearance": 6,
            "$.app.nested": 7,
            "$.app.nested['a b']": 7,
            "$.packs": 9,
            "$.packs[0]": 10,
            "$.packs[1]": 11,
            "$.packs[1].extends": 11,
            "$.packs[1].deep": 12,
            "$.packs[1].deep[0]": 12,
            "$.packs[1].deep[0][0]": 12,
            "$.packs[1].deep[0][1]": 12,
            "$.packs[1].deep[1]": 13,
            "$.packs[1].deep[1].k": 13,
        ])
    }

    @Test(arguments: answerRows)
    fileprivate func theAnswerReads(row: AnswerRow) {
        #expect(row.answer == row.expected)
        #expect(!row.answer.contains("correct format"))
    }
}

private struct NameRow: CustomTestStringConvertible, Sendable {
    let file: String
    let text: String
    let name: String
    let line: Int?
    var holds = true
    var testDescription: String { "\(file): \(name)" }
}

private struct AnswerRow: CustomTestStringConvertible, Sendable {
    let name: String
    let answer: String
    let expected: String
    var testDescription: String { name }
}

private let commented = """
// top
{
  /* two
     lines */
  "app": { // here
    /* x */ "appearance": "dork",
    "nested": {"a b": 1}
  },
  "packs": [
    "one", /* c */
    {"extends": "x",
     "deep": [[1, 2],
        {"k": true}]},
  ],
}
"""

private let unknownType = """
{
  "actions": {
    "deploy.prod": {
      "type": "comand"
    },
    "logs": { "type": "command", "command": "make logs" }
  },
  "packs": [
    "./team",
    { "path": "./mine" }
  ],
  "workspaceGroups": {
    "byCwd": {
      "~/src/my app": {
        "contextMenu": [
          { "action": "deploy.prod" },
          { "action": "deplyo" }
        ]
      }
    }
  },
  "ui": { "newWorkspace": { "action": "nope" } }
}
"""

private let names = """
{
  "actions": {
    "deploy.prod": {
      "type": "command", "command": "make deploy-prod"
    },
    "logs": { "title": "Logs" }
  },
  "packs": [
    "./team",
    { "path": "./mine" }
  ],
  "workspaceGroups": {
    "byCwd": {
      "~/src/my app": {
        "contextMenu": [
          { "action": "deploy.prod" },
          { "action": "deplyo" }
        ]
      }
    }
  },
  "ui": { "newWorkspace": { "action": "nope" } }
}
"""

private let commandByName = """
{
  "actions": {
    "deploy": {
      "type": "workspaceCommand",
      "name": "release"
    }
  }
}
"""

private let fromAPack = """
{
  "packs": ["./team.json"],
  "ui": { "newWorkspace": { "action": "release" } }
}
"""

private let spacesAroundNames = """
{
  "actions": {
    " deploy ": { "type": "workspaceCommand", "commandName": "release" },
    " notes ": { "title": "Notes" }
  },
  "remoteTmux": {
    "brokers": { " work ": { "executable": "/nope/ssh-broker" } }
  }
}
"""

private let secondNames = """
{
  "ui": {
    "newWorkspace": {
      "rightClick": [
        { "action": "cmux.newTerminal" },
        { "action": "deplyo" }
      ]
    }
  },
  "surfaceTabBarButtons": [
    "newTerminal",
    { "id": "d", "action": "deplyo" }
  ]
}
"""

private let nameRows: [NameRow] = [
    NameRow(file: "unknown type", text: unknownType, name: "actions.deploy.prod.type", line: 4),
    NameRow(file: "names", text: names, name: "packs.Index 0", line: 9),
    NameRow(file: "names", text: names, name: "packs[0]", line: 9),
    NameRow(file: "names", text: names, name: "packs[1]", line: 10),
    NameRow(file: "names", text: names, name: "workspaceGroups.byCwd[~/src/my app].contextMenu[1]", line: 17),
    NameRow(file: "names", text: names, name: "ui.newWorkspace.action", line: 22),
    NameRow(file: "names", text: names, name: "actions.logs", line: 6),
    NameRow(file: "names", text: names, name: "actions.logs.type", line: 6, holds: false),
    NameRow(file: "names", text: names, name: "nothing.here", line: nil, holds: false),
    NameRow(file: "names", text: names, name: "root", line: 1, holds: false),
    NameRow(file: "command by name", text: commandByName, name: "actions.deploy.name", line: 5),
    NameRow(file: "from a pack", text: fromAPack, name: "ui.newWorkspace.action", line: 3),
    NameRow(file: "from a pack", text: fromAPack, name: "ui.surfaceTabBar.buttons[1]", line: 3, holds: false),
    NameRow(file: "spaces around names", text: spacesAroundNames, name: "actions.notes", line: 4),
    NameRow(file: "spaces around names", text: spacesAroundNames, name: "remoteTmux.brokers.work", line: 7),
    NameRow(file: "second names", text: secondNames, name: "ui.newWorkspace.rightClick[1]", line: 6),
    NameRow(file: "second names", text: secondNames, name: "surfaceTabBarButtons[1]", line: 12),
    NameRow(file: "second names", text: secondNames, name: "ui.newWorkspace.contextMenu[1]", line: 6),
    NameRow(file: "second names", text: secondNames, name: "ui.surfaceTabBar.buttons[1]", line: 12),
]

private let answerRows: [AnswerRow] = [
    AnswerRow(
        name: "no problem",
        answer: CmuxConfigFileReport.answer(path: "/x/cmux.json", problems: []),
        expected: "OK Reloaded config"
    ),
    AnswerRow(
        name: "one problem",
        answer: CmuxConfigFileReport.answer(path: "/x/cmux.json", problems: [
            CmuxConfigFileProblem(line: 4, place: "actions.deploy.type", words: "Unknown action type 'comand'"),
        ]),
        expected: """
        ERROR: cmux.json has 1 problem and was not fully applied. The terminal config was reloaded.
        /x/cmux.json:4: actions.deploy.type: Unknown action type 'comand'
        """
    ),
    AnswerRow(
        name: "two, one without a line and one about the whole file",
        answer: CmuxConfigFileReport.answer(path: "/x/cmux.json", problems: [
            CmuxConfigFileProblem(line: 1, place: "", words: "expected object, got array"),
            CmuxConfigFileProblem(line: nil, place: "packs", words: "Pack cycle ignored."),
        ]),
        expected: """
        ERROR: cmux.json has 2 problems and was not fully applied. The terminal config was reloaded.
        /x/cmux.json:1: expected object, got array
        /x/cmux.json: packs: Pack cycle ignored.
        """
    ),
    AnswerRow(
        name: "a file that can't be read, with a line",
        answer: CmuxConfigFileReport.answer(cannotBeRead: CmuxConfigFileReport.message(
            path: "/x/cmux.json", line: 4, words: "No value for key in object"
        )),
        expected: "ERROR: cmux.json can't be read: /x/cmux.json:4: No value for key in object. "
            + "cmux.json was not applied; the terminal config was reloaded."
    ),
    AnswerRow(
        name: "a file that can't be read, without a line",
        answer: CmuxConfigFileReport.answer(cannotBeRead: CmuxConfigFileReport.message(
            path: "/x/cmux.json", line: nil, words: "unterminated block comment"
        )),
        expected: "ERROR: cmux.json can't be read: /x/cmux.json: unterminated block comment. "
            + "cmux.json was not applied; the terminal config was reloaded."
    ),
]
