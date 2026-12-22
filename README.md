# Skill Atlas

<img src="icon/preview.png" width="96" alt="">

A Mac app that shows which skills, instruction files (`CLAUDE.md`, `AGENTS.md`) and MCP servers Claude Code, Codex and Antigravity use, and where they live. It can also switch skills off, everywhere or for one project, and update them.

![Skill Atlas showing the skills of a project](docs/screenshot.png)

## Install

Download the DMG from [Releases](https://github.com/TimBroddin/skill-atlas/releases) and drag the app to Applications. Needs macOS 15 or later.

It reads your home folder and the projects Claude and Codex know about, so it isn't sandboxed. Possible API keys in MCP settings are masked. The app sends nothing anywhere itself; checking for and installing updates runs `npx skills` and `claude plugin update`, which go online.

Antigravity support follows its documentation and hasn't been tested against the app.

## Build and run

    scripts/build-app.sh
    open "dist/Skill Atlas.app"

Needs Xcode 26 or later. The icon is `icon/AppIcon.icon`; open it in Icon Composer to change it.

## What it changes

| Action | What happens |
|---|---|
| Switch a Claude skill | `skillOverrides` in `~/.claude/settings.json`, or the project's `.claude/settings.local.json` |
| Switch a Claude plugin | `claude plugin enable` or `disable` |
| Switch an inherited Claude skill or plugin for one project | `skillOverrides` or `enabledPlugins` in the project's `.claude/settings.local.json`. Codex ignores skill switches in project settings. |
| Switch a Codex skill | `[[skills.config]]` in `~/.codex/config.toml`, for every copy |
| Update a shared skill | `npx skills update <name> -g`. A skill that fails the tool's security audit is refused. |
| Update a Claude plugin | `claude plugin update <plugin>` |

Config files and skill folders are copied to `~/Library/Application Support/SkillAtlas/Backups` first. Plugin commands are left to Claude and have no backup. Nothing is ever deleted, and backups are not cleaned up automatically.

## Try it safely

    open --env ATLAS_HOME=/path/to/another/home "dist/Skill Atlas.app"

## Tests

    swift test
    ATLAS_LIVE=1 swift test --filter LiveTests   # reads your real setup, writes nothing to it

## Release

    NOTARY_PROFILE=<keychain profile> scripts/release.sh --publish

Signs with your Developer ID, notarizes, and publishes a DMG. Set the version in `scripts/build-app.sh`. Setup is described in the script.

## License

[MIT](LICENSE). Uses [TOMLDecoder](https://github.com/dduan/TOMLDecoder), also MIT.
