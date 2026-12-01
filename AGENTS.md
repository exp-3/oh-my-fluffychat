<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Instructions for Coding Agents

Read [CONTRIBUTING.md](CONTRIBUTING.md) for the full contribution guidelines and code examples.

No repository collaborator access is required to open a pull request.

## Contributing Guidelines

1. When the user asks you to open a pull request for a bug fix, check whether the bug was introduced in this fork and whether it also affects [upstream FluffyChat](https://github.com/krille-chan/fluffychat). If upstream is affected, recommend submitting the fix there first. Remind the user that upstream does not welcome AI-generated patches or pull requests, and ask them to prepare the patch and submit the upstream pull request manually.
2. This fork welcomes AI-assisted and AI-generated contributions, including Vibe Coding. If you use Wishing Programming or skip a detailed review of the changes, using a top-tier frontier model is recommended.
3. Prefer each pull request to contain a single commit and focus on one change topic.
4. Do not add merge commits. Use rebases.
5. Keep each pull request focused on one change; split larger changes into separate pull requests.
6. [Signing your commits](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits) is recommended. If commit signing is already configured, sign commits whenever possible; configuring commit signing is not required.
7. Format the commit message as [Conventional Commits](https://www.conventionalcommits.org).
8. If you plan to contribute a new feature, consider discussing it with this repository's maintainers before starting implementation. If you have already implemented it for your own use, feel free to open a pull request directly.
9. Prefer simple, maintainable solutions over complexity.
10. Upstream manages its `.arb` translations through [Weblate](https://hosted.weblate.org/projects/fluffychat/). When adding new features to this fork, you may add the new strings and their translations directly to `.arb` files. For missing translations of existing upstream strings, please use Weblate.
11. Add comments only for workarounds with an upstream issue link or for unusual decisions that require a rationale.
12. Avoid overengineering and abstractions used only once; fit code to the current architecture.
13. Avoid using `else` and prefer function guards, early returns and `switch`.
14. Do not add functionality in platform directories. Use external packages for platform channels. Remove existing workarounds where possible and do not add new ones, except for edge cases such as the iOS Notification Service Extension.
15. Keep dependencies and external packages minimal and maintained.

## Code Style

Keep code clean, simple, and readable. Application source is under `/lib`; the entry point is `/lib/main.dart`.

### Directory Structure:

- /lib
  - /config
  - /utils
  - /pages
    - /chat
      - chat.dart
      - chat_view.dart
    - /chat_list
      - chat_list.dart
      - chat_list_view.dart
    - Controller and view files
  - /widgets
    - /layouts
  - main.dart

Keep business models in the Matrix Dart SDK; extend them under `/utils` instead of duplicating them in the application source.

### Separation of Controllers and Views

Use stateful widgets as controllers and stateless widgets as views. Controllers own state and actions; views receive state, build the widget tree, and pass callbacks back.

Keep view code descriptive. Put other parameters and logic in the controller; put nontrivial view calculations in `/lib/utils/`.

Use lower_snake_case file names. Suffix views with `View` and controllers with `Controller`. Pass widget callbacks back to views where possible; call one-line view methods directly only when they need no parameters.

### Formatting

Run `flutter format lib` and keep the code free of formatting errors.

### Code Analyzis

Keep Dart code free of errors and warnings. Use [flutter_lints](https://pub.dev/packages/flutter_lints) and the additional rules in `analysis_options.yaml`.
