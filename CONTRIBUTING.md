<!--
SPDX-FileCopyrightText: 2019-Present Christian Kußowski
SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat

SPDX-License-Identifier: AGPL-3.0-or-later
-->

# Contributing to Oh-My-FluffyChat
Contributions are welcome from everyone. You do not need to be a repository collaborator to open a pull request.

To improve the process please make sure that you read the following guidelines carefully:

## Contributing Guidelines

1. When fixing a bug, check whether it was introduced in this fork and whether it also affects [upstream FluffyChat](https://github.com/krille-chan/fluffychat). If upstream is affected, submit the fix upstream first.
2. This fork welcomes AI-assisted and AI-generated contributions, including Vibe Coding. If you use Wishing Programming or skip a detailed review of the changes, we recommend using a top-tier frontier model. Well-designed, practical changes and good code quality improve the chances of acceptance.
3. Prefer each pull request to contain a single commit and focus on one change topic.
4. Do not add merge commits. Use rebases. As an exception, the repository owner uses merge commits when synchronizing changes from upstream.
5. Every Pull Request should change only one thing. For bigger changes it is often better to split them up in multiple Pull Requests.
6. [Signing your commits](https://docs.github.com/en/authentication/managing-commit-signature-verification/signing-commits) is recommended.
7. Format the commit message as [Conventional Commits](https://www.conventionalcommits.org).
8. If you plan to contribute a new feature, consider discussing it with this repository's maintainers before starting implementation. If you have already implemented it for your own use, feel free to open a pull request directly.
9. Prefer simple and easy to maintain solutions over complexity and fancy ones.
10. Upstream manages its `.arb` translations through [Weblate](https://hosted.weblate.org/projects/fluffychat/). When adding new features to this fork, you may add the new strings and their translations directly to `.arb` files. For missing translations of existing upstream strings, please use Weblate.
11. Do not comment your code! Code comments are a sign that the code is not self-explanatory. Instead use comments to mark workarounds (always with a link to the upstream problem!) or explain **why** something is done in an unusual way.
12. Do not overengineer something. Not everything needs to be abstracted, if it isn't used in more than one place. Code must fit in the current architecture.
13. Avoid using `else` and prefer function guards, early returns and `switch`.
14. Do not add functionality in the platform-directories. We try to not differ from the default as these creates huge conflicts on upgrading Flutter versions. We do not have our own platform channels but abstracted them in external packages. We must try to get rid of existing workarounds and not extend them! Exceptions are for edge cases like the Notification Service Extension on iOS.
15. Keep all dependencies and external packages minimal. Make sure that new packages are well maintained and no threat to future dependency hell.

# Code Style

FluffyChat tries to be as minimal as possible even in the code style. We try to keep the code clean, simple and easy to read. The source code of the app is under `/lib` with the main entry point `/lib/main.dart`.

<!-- editorconfig-checker-disable -->
<!-- prettier-ignore-start -->

<!-- START doctoc generated TOC please keep comment here to allow auto update -->
<!-- DON'T EDIT THIS SECTION, INSTEAD RE-RUN doctoc TO UPDATE -->
**Table of Contents**

- [Directory Structure:](#directory-structure)
- [Separation of Controllers and Views](#separation-of-controllers-and-views)
- [Formatting](#formatting)
- [Code Analyzis](#code-analyzis)

<!-- END doctoc generated TOC please keep comment here to allow auto update -->

<!-- prettier-ignore-end -->
<!-- editorconfig-checker-enable -->

### Directory Structure:


- /lib
  - /config
    - app_config.dart
    - ...Constants, styles and other configurations
  - /utils
    - handy_function.dart
    - ...Helper functions and extensions
  - /pages
    - /chat
      - chat.dart
      - chat_view.dart
    - /chat_list
      - chat_list.dart
      - chat_list_view.dart
    - ...The pages of the app separated in Controllers and Views
  - /widgets
    - /layouts
    - ...Custom widgets created for this project
  - main.dart


Most of the business model is in the Matrix Dart SDK. We try to not keep a model inside of the source code but extend it under `/utils`.

### Separation of Controllers and Views

We split views and controller logic with stateful widgets as controller where the build method just builds a stateless widget which receives the state as the only parameter. A common controller would look like this:

```dart
// /lib/controller/enter_name_controller.dart
import 'package:flutter/material.dart';

class EnterName extends StatefulWidget {
  @override
  EnterNameController createState() => EnterNameController();
}

class EnterNameController extends State<EnterName> {
  final TextEditingController textEditingController = TextEditingController();
  String name = 'Unknown';

  /// Changes the name with the content in the textfield. If the textfield is
  /// empty, this breaks up and displays a SnackBar.
  void setNameAction() {
    if (textEditingController.text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('You have not entered your name'),
        ),
      );
      return;
    }
    setState(() => name = textEditingController.text);
  }

  @override
  Widget build(BuildContext context) => EnterNameView(this);
}
```

So we have a controller for a `EnterName` view which as a `TextEditingController`, a state `name` and an action `void setNameAction()`. Actions must always be methods of a type, that we dont need to pass parameters in the corresponding view class.

The view class could look like this:

```dart
// /lib/views/enter_name_view.dart
import 'package:flutter/material.dart';

class EnterNameView extends StatelessWidget {
  final EnterNameController controller;

  const EnterNameView(this.controller, {Key key}) : super(key: key);
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text('Your name: ${controller.name}'),
      ),
      body: Center(
        child: TextField(
          controller: controller.textEditingController,
        ),
      ),
      floatingActionButton: FloatingActionButton(
        onPressed: controller.setNameAction,
        child: Icon(Icons.save),
      ),
    );
  }
}
```

Views should just contain code which describes the view. All other parameters or logic should be in the controller. The job of the view class is just to take the current state and build the widget tree and pipe the callbacks back. If there is any calulation necessary which is not solveable as a simple if-else or switch statement, it should be done in an external helper function unter `/lib/utils/`.

All file names must be lower_snake_case. All views must have a `View` suffix and all controller must have a `Controller` suffix. Widgets may have a controller too but they should pass the callbacks back to the view where possible. Calling one line methods directly in the view is only recommended if there is no need to pass a parameter.

To perform an action on state initialization we use the initState method:
```dart
@override
  void initState() {
    // TODO: implement initState
    super.initState();
  }
```

And the dispose method to perform an action on disposing:
```dart
@override
  void dispose() {
    // TODO: implement dispose
    super.dispose();
  }
```

To run code after the widget was created first we use the WidgetBindings in the initState:
```dart
@override
  void initState() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Do something when build is finished
    });
    super.initState();
  }
```

### Formatting

We do not allow code with wrong formatting. Please run `flutter format lib` if your IDE doesn't do this automatically.

### Code Analyzis

We do not allow codes with dart errors or warnings. We use the [flutter_lints](https://pub.dev/packages/flutter_lints) package for static code analysis with additional rules under `analysis_options.yaml`.

### Code Checks CI

Repository checks run alongside dependency resolution, Dart fixes, and formatting. Once preparation succeeds, analysis and dependency checks, Dart code analysis, unused code checks, and three test shards run in parallel. Each job checks out the triggering commit and applies the same prepared source repairs and dependency lock before resolving dependencies with `--enforce-lockfile`.

Unused code, file, and translation checks run as three parallel matrix jobs (`code`, `files`, and `l10n`). A failing check does not cancel the other checks, and the `code_tests` job waits for every matrix job.

Tests use Flutter's `--total-shards=3` with shard indices 0, 1, and 2. A failing shard does not cancel the other shards. Each shard uploads a JSON report with test events and timestamps as `test-results-shard-0`, `test-results-shard-1`, or `test-results-shard-2`, including on test failure when the report is available. Reports are retained for seven days to help compare durations and shard balance.

The `code_tests` job aggregates every required result and fails if any required job fails, is cancelled, or is skipped. On pushes to `main`, automatic repairs are committed after the checks finish, including when a check fails.

### Setting values

Settings use their declared storage types. Values with the wrong type fall back to the configured or built-in default without rewriting storage during a read. The settings layer does not restrict string choices, numeric ranges, or URL formats.

The advanced editor uses `parseInput` to convert input to the declared type and keeps input with an invalid format in the dialog with an error. String lists use JSON arrays, and nullable booleans accept `true`, `false`, or `null`. Existing fallbacks remain where settings are used.

### Release versioning

Use a release title such as `v2.11.6-I` or `2.11.6`. Titles must contain three numeric components and may end with an uppercase letter revision. Release builds, including prerelease debug builds, embed this title without the leading `v` through `APP_RELEASE_VERSION`. Local builds without this define use the package version.

Update checks read the title first and fall back to the tag if the title is not a supported version. Versions are ordered by their three numeric components, then their revision: no suffix, A through Z, AA, AB, and so on. Only a higher remote version prompts an update. The `latestReleaseApiUrl` advanced setting selects the GitHub-compatible release endpoint. Checks are enabled by default on all native platforms and skipped on web. Windows links directly to the installer, while other platforms open the release page to choose a download.

Native builds use the three numeric components as their build name and `3580 + github.run_number` as their build number. Windows installers receive `major.minor.patch.build`, and Debian packages receive `major.minor.patch+build`. Rerunning the same workflow keeps the build number. Keep the release workflow run counter continuous if reorganizing workflows. Builds fail if a version component exceeds 65535 or the build number exceeds 9999, rather than wrapping a platform field.

### Optional Firebase CI configuration

To enable Firebase checks in Code Checks and Firebase Messaging in debug Android builds, configure the repository secret `GOOGLE_SERVICES_JSON` with the complete contents of the Android Firebase configuration file. Its client package name must match `applicationId` in `android/app/build.gradle.kts`.

CI checks the project number, project ID, matching client's mobile SDK app ID, and API key before enabling Firebase. If the secret is unavailable, invalid, or incomplete, Firebase steps are skipped with a notice; the regular analysis, tests, and debug builds still run. Fork pull requests without access to the secret also skip Firebase steps.

When Firebase is configured, all three test shards enable Firebase Messaging, and only shard 0 runs the additional Firebase analysis.
