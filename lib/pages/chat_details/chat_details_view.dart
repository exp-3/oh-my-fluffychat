// SPDX-FileCopyrightText: 2019-Present Christian Kußowski
// SPDX-FileCopyrightText: 2019-Present Contributors to FluffyChat and Oh-My-FluffyChat
//
// SPDX-License-Identifier: AGPL-3.0-or-later

import 'package:fluffychat/config/app_config.dart';
import 'package:fluffychat/l10n/l10n.dart';
import 'package:fluffychat/pages/chat_details/chat_details.dart';
import 'package:fluffychat/pages/chat_details/participant_list_item.dart';
import 'package:fluffychat/pages/settings/settings.dart';
import 'package:fluffychat/utils/adaptive_bottom_sheet.dart';
import 'package:fluffychat/utils/matrix_sdk_extensions/matrix_locals.dart';
import 'package:fluffychat/utils/platform_infos.dart';
import 'package:fluffychat/utils/translation/translation_languages.dart';
import 'package:fluffychat/utils/translation/translation_models.dart';
import 'package:fluffychat/utils/translation/translation_runtime.dart';
import 'package:fluffychat/utils/verified_room_extension.dart';
import 'package:fluffychat/widgets/avatar.dart';
import 'package:fluffychat/widgets/chat_settings_popup_menu.dart';
import 'package:fluffychat/widgets/future_loading_dialog.dart';
import 'package:fluffychat/widgets/layouts/max_width_body.dart';
import 'package:fluffychat/widgets/layouts/settings_spacing.dart';
import 'package:fluffychat/widgets/matrix.dart';
import 'package:flutter_linkify/flutter_linkify.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:matrix/matrix.dart';

import '../../utils/url_launcher.dart';
import '../../widgets/mxc_image_viewer.dart';
import '../../widgets/qr_code_viewer.dart';

class ChatDetailsView extends StatelessWidget {
  final ChatDetailsController controller;

  const ChatDetailsView(this.controller, {super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    final room = Matrix.of(
      context,
    ).client.getRoomById(RoomId(controller.roomId!));
    if (room == null) {
      return Scaffold(
        appBar: AppBar(title: Text(L10n.of(context).oopsSomethingWentWrong)),
        body: Center(
          child: Text(L10n.of(context).youAreNoLongerParticipatingInThisChat),
        ),
      );
    }

    final directChatMatrixID = room.directChatMatrixID;
    final roomAvatar = room.avatar;

    return StreamBuilder(
      stream: room.client.onRoomState.stream.where(
        (update) => update.roomId == room.id,
      ),
      builder: (context, snapshot) {
        var members = room.getParticipants().toList()
          ..sort((b, a) => a.powerLevel.level.compareTo(b.powerLevel.level));
        members = members.take(10).toList();
        final avatarActions = [
          if (PlatformInfos.isMobile) AvatarAction.camera,
          AvatarAction.file,
          if (room.avatar != null || room.toString().isEmpty)
            AvatarAction.remove,
        ];

        final avatarButtonStyle = IconButton.styleFrom(
          backgroundColor: theme.colorScheme.primaryContainer,
          foregroundColor: theme.colorScheme.onPrimaryContainer,
          shadowColor: theme.colorScheme.shadow,
          elevation: 2,
        );
        final actualMembersCount =
            (room.summary.mInvitedMemberCount ?? 0) +
            (room.summary.mJoinedMemberCount ?? 0);
        final canRequestMoreMembers = members.length < actualMembersCount;
        final iconColor = theme.textTheme.bodyLarge!.color;
        final displayname = room.getLocalizedDisplayname(
          MatrixLocals(L10n.of(context)),
        );
        return Scaffold(
          appBar: AppBar(
            leading:
                controller.widget.embeddedCloseButton ??
                const Center(child: BackButton()),
            elevation: theme.appBarTheme.elevation,
            actions: <Widget>[
              if (room.canonicalAlias.isNotEmpty)
                IconButton(
                  tooltip: L10n.of(context).share,
                  icon: const Icon(Icons.qr_code_rounded),
                  onPressed: () =>
                      showQrCodeViewer(context, room.canonicalAlias),
                )
              else if (directChatMatrixID != null)
                IconButton(
                  tooltip: L10n.of(context).share,
                  icon: const Icon(Icons.qr_code_rounded),
                  onPressed: () =>
                      showQrCodeViewer(context, directChatMatrixID),
                ),
              if (controller.widget.embeddedCloseButton == null)
                ChatSettingsPopupMenu(room, false),
            ],
            title: Text(L10n.of(context).chatDetails),
            backgroundColor: theme.appBarTheme.backgroundColor,
          ),
          body: MaxWidthBody(
            contentPadding: EdgeInsets.zero,
            child: ListView.builder(
              physics: const NeverScrollableScrollPhysics(),
              shrinkWrap: true,
              padding: const EdgeInsets.symmetric(
                vertical: SettingsSpacing.inset,
              ),
              itemCount: members.length + 1 + (canRequestMoreMembers ? 1 : 0),
              itemBuilder: (BuildContext context, int i) => i == 0
                  ? Column(
                      crossAxisAlignment: .stretch,
                      children: <Widget>[
                        Center(
                          child: Stack(
                            children: [
                              Hero(
                                tag:
                                    controller.widget.embeddedCloseButton !=
                                        null
                                    ? 'embedded_content_banner'
                                    : 'content_banner',
                                child: Avatar(
                                  mxContent: room.avatar,
                                  name: displayname,
                                  size: Avatar.defaultSize * 2.5,
                                  animated: true,
                                  onTap: roomAvatar != null
                                      ? () => showDialog(
                                          context: context,
                                          builder: (_) =>
                                              MxcImageViewer(roomAvatar),
                                        )
                                      : null,
                                ),
                              ),
                              if (!room.isDirectChat &&
                                  room.canChangeStateEvent(
                                    EventTypes.RoomAvatar,
                                  ))
                                Positioned(
                                  bottom: 0,
                                  right: 0,
                                  child: avatarActions.length == 1
                                      ? IconButton(
                                          style: avatarButtonStyle,
                                          tooltip: L10n.of(
                                            context,
                                          ).editRoomAvatar,
                                          onPressed: () =>
                                              controller.setAvatarAction(
                                                avatarActions.single,
                                              ),
                                          icon: const Icon(
                                            Icons.camera_alt_outlined,
                                          ),
                                        )
                                      : PopupMenuButton<AvatarAction>(
                                          style: avatarButtonStyle,
                                          tooltip: L10n.of(
                                            context,
                                          ).editRoomAvatar,
                                          onSelected:
                                              controller.setAvatarAction,
                                          icon: const Icon(
                                            Icons.camera_alt_outlined,
                                          ),
                                          itemBuilder: (context) => [
                                            for (final action in avatarActions)
                                              PopupMenuItem(
                                                value: action,
                                                child: Row(
                                                  mainAxisSize: .min,
                                                  spacing: 12,
                                                  children: [
                                                    Icon(switch (action) {
                                                      AvatarAction.camera =>
                                                        Icons
                                                            .camera_alt_outlined,
                                                      AvatarAction.file =>
                                                        Icons.photo_outlined,
                                                      AvatarAction.remove =>
                                                        Icons.delete_outlined,
                                                    }),
                                                    Text(switch (action) {
                                                      AvatarAction.camera =>
                                                        L10n.of(
                                                          context,
                                                        ).openCamera,
                                                      AvatarAction.file =>
                                                        L10n.of(
                                                          context,
                                                        ).openGallery,
                                                      AvatarAction.remove =>
                                                        L10n.of(context).delete,
                                                    }),
                                                  ],
                                                ),
                                              ),
                                          ],
                                        ),
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.all(8.0),
                          child: Center(
                            child: TextButton.icon(
                              onPressed:
                                  room.isDirectChat ||
                                      !room.canChangeStateEvent(
                                        EventTypes.RoomName,
                                      )
                                  ? null
                                  : controller.setDisplaynameAction,
                              icon:
                                  room.isDirectChat ||
                                      !room.canChangeStateEvent(
                                        EventTypes.RoomName,
                                      )
                                  ? null
                                  : Icon(Icons.edit_outlined, size: 16),

                              style: TextButton.styleFrom(
                                foregroundColor: theme.colorScheme.onSurface,
                                iconColor: theme.colorScheme.onSurface,
                                disabledForegroundColor:
                                    theme.colorScheme.onSurface,
                              ),
                              label: Row(
                                mainAxisSize: .min,
                                spacing: 4,
                                children: [
                                  if (room.allUsersVerified)
                                    Icon(
                                      Icons.verified,
                                      color: Theme.of(
                                        context,
                                      ).colorScheme.primary,
                                      size: 18,
                                    ),
                                  Text(
                                    displayname,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 18,
                                      fontWeight: FontWeight.normal,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        StreamBuilder(
                          stream: room.client.onSync.stream.where(
                            (s) =>
                                s.accountData?.any(
                                  (data) => data.type == 'm.push_rules',
                                ) ??
                                false,
                          ),
                          builder: (context, _) => Wrap(
                            alignment: .center,
                            spacing: SettingsSpacing.actions,
                            runSpacing: SettingsSpacing.actions,
                            children: [
                              _MainChatDetailsButton(
                                onPressed: () =>
                                    context.go('/rooms/${room.id}/search'),
                                label: L10n.of(context).search,
                                icon: Icons.search,
                              ),
                              _MainChatDetailsButton(
                                onPressed: () => context.push(
                                  '/rooms/${room.id}/details/emotes',
                                ),
                                label: L10n.of(context).stickers,
                                icon: Icons.emoji_emotions_outlined,
                              ),
                              _MainChatDetailsButton(
                                onPressed: () => showFutureLoadingDialog(
                                  context: context,
                                  future: () => room.setPushRuleState(
                                    room.pushRuleState == PushRuleState.notify
                                        ? PushRuleState.mentionsOnly
                                        : PushRuleState.notify,
                                  ),
                                ),
                                label: L10n.of(context).mute,
                                icon: Icons.notifications_off_outlined,
                                isActive:
                                    room.pushRuleState != PushRuleState.notify,
                              ),
                              _RoomTranslationButton(room),
                            ],
                          ),
                        ),
                        if (room.canChangeStateEvent(EventTypes.RoomTopic) ||
                            room.topic.isNotEmpty) ...[
                          const SizedBox(height: SettingsSpacing.section),
                          ListTile(
                            title: Text(
                              L10n.of(context).chatDescription,
                              style: TextStyle(
                                color: theme.colorScheme.secondary,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            trailing:
                                room.canChangeStateEvent(EventTypes.RoomTopic)
                                ? IconButton(
                                    onPressed: controller.setTopicAction,
                                    tooltip: L10n.of(
                                      context,
                                    ).setChatDescription,
                                    icon: const Icon(Icons.edit_outlined),
                                  )
                                : null,
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16.0,
                            ),
                            child: SelectableLinkify(
                              text: room.topic.isEmpty
                                  ? L10n.of(context).noChatDescriptionYet
                                  : room.topic,
                              textScaleFactor: MediaQuery.textScalerOf(
                                context,
                              ).scale(1),
                              options: const LinkifyOptions(humanize: false),
                              linkStyle: const TextStyle(
                                color: Colors.blueAccent,
                                decorationColor: Colors.blueAccent,
                              ),
                              style: TextStyle(
                                fontSize: 14,
                                fontStyle: room.topic.isEmpty
                                    ? FontStyle.italic
                                    : FontStyle.normal,
                                color: theme.textTheme.bodyMedium!.color,
                                decorationColor:
                                    theme.textTheme.bodyMedium!.color,
                              ),
                              onOpen: (url) =>
                                  UrlLauncher(context, url.url).launchUrl(),
                            ),
                          ),
                        ],
                        if (!room.isDirectChat) ...[
                          Divider(
                            height: SettingsSpacing.section,
                            color: theme.dividerColor,
                          ),
                          ListTile(
                            leading: CircleAvatar(
                              backgroundColor:
                                  theme.colorScheme.surfaceContainer,
                              foregroundColor: iconColor,
                              child: const Icon(
                                Icons.admin_panel_settings_outlined,
                              ),
                            ),
                            title: Text(L10n.of(context).accessAndVisibility),
                            subtitle: Text(
                              L10n.of(context).accessAndVisibilityDescription,
                            ),
                            onTap: () => context.push(
                              '/rooms/${room.id}/details/access',
                            ),
                            trailing: const Icon(Icons.chevron_right_outlined),
                          ),
                          ListTile(
                            title: Text(L10n.of(context).chatPermissions),
                            subtitle: Text(
                              L10n.of(context).whoCanPerformWhichAction,
                            ),
                            leading: CircleAvatar(
                              backgroundColor:
                                  theme.colorScheme.surfaceContainer,
                              foregroundColor: iconColor,
                              child: const Icon(Icons.tune_outlined),
                            ),
                            trailing: const Icon(Icons.chevron_right_outlined),
                            onTap: () => context.push(
                              '/rooms/${room.id}/details/permissions',
                            ),
                          ),
                        ],
                        Divider(
                          height: SettingsSpacing.section,
                          color: theme.dividerColor,
                        ),
                        ListTile(
                          title: Text(
                            L10n.of(
                              context,
                            ).countParticipants(actualMembersCount),
                            style: TextStyle(
                              color: theme.colorScheme.secondary,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          trailing: !room.isDirectChat && room.canInvite
                              ? TextButton.icon(
                                  icon: Icon(Icons.add),
                                  label: Text(L10n.of(context).invite),
                                  onPressed: () =>
                                      context.go('/rooms/${room.id}/invite'),
                                )
                              : null,
                        ),
                      ],
                    )
                  : i < members.length + 1
                  ? ParticipantListItem(members[i - 1])
                  : ListTile(
                      title: Text(
                        L10n.of(context).loadCountMoreParticipants(
                          (actualMembersCount - members.length),
                        ),
                      ),
                      onTap: () => context.push(
                        '/rooms/${controller.roomId!}/details/members',
                      ),
                      trailing: const Icon(Icons.chevron_right_outlined),
                    ),
            ),
          ),
        );
      },
    );
  }
}

class _RoomTranslationButton extends StatelessWidget {
  final Room room;
  const _RoomTranslationButton(this.room);

  @override
  Widget build(BuildContext context) {
    final runtime = TranslationRuntime.instance;
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final control = runtime.roomControl(room);
        final l10n = L10n.of(context);
        return _MainChatDetailsButton(
          label: l10n.translateRoom,
          icon: Icons.translate_outlined,
          isActive: control.value,
          onPressed: () => showAdaptiveBottomSheet<void>(
            context: context,
            builder: (_) => _RoomTranslationSettingsSheet(room),
          ),
        );
      },
    );
  }
}

class _RoomTranslationSettingsSheet extends StatelessWidget {
  final Room room;
  const _RoomTranslationSettingsSheet(this.room);

  @override
  Widget build(BuildContext context) {
    final runtime = TranslationRuntime.instance;
    final l10n = L10n.of(context);
    return AnimatedBuilder(
      animation: runtime,
      builder: (context, _) {
        final control = runtime.roomControl(room);
        final language = runtime.roomLanguage(room);
        final defaultLabel = switch (runtime.scope) {
          TranslationScope.allRooms => l10n.translationScopeAllRooms,
          TranslationScope.unencryptedRooms =>
            l10n.translationScopeUnencryptedRooms,
          TranslationScope.none => l10n.translationScopeNone,
        };
        return SafeArea(
          child: ListView(
            shrinkWrap: true,
            padding: const EdgeInsets.all(SettingsSpacing.inset),
            children: [
              Text(
                l10n.automaticTranslationForThisRoom,
                style: Theme.of(context).textTheme.titleLarge,
              ),
              const SizedBox(height: SettingsSpacing.field),
              DropdownButtonFormField<String>(
                key: ValueKey(('translation', control.overrideValue)),
                initialValue: control.overrideValue == null
                    ? 'default'
                    : control.overrideValue!
                    ? 'on'
                    : 'off',
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.roomAutomaticTranslation,
                ),
                items: [
                  DropdownMenuItem(
                    value: 'default',
                    child: Text(l10n.roomTranslationFollowDefault),
                  ),
                  DropdownMenuItem(
                    value: 'on',
                    child: Text(l10n.roomTranslationAlwaysOn),
                  ),
                  DropdownMenuItem(
                    value: 'off',
                    child: Text(l10n.roomTranslationAlwaysOff),
                  ),
                ],
                onChanged: control.canChange
                    ? (value) => runtime.setRoomTranslationOverride(
                        room,
                        value == 'default' ? null : value == 'on',
                      )
                    : null,
              ),
              const SizedBox(height: SettingsSpacing.related),
              Text(
                control.reason == RoomTranslationLockReason.globallyDisabled
                    ? l10n.translationDisabledGlobally
                    : l10n.translationDefaultForRoom(defaultLabel),
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: SettingsSpacing.field),
              DropdownButtonFormField<String>(
                key: ValueKey(('language', language)),
                initialValue: language ?? '',
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: l10n.roomCommunicationLanguage,
                ),
                items: [
                  DropdownMenuItem(
                    value: '',
                    child: Text(l10n.roomLanguageFollowGlobal),
                  ),
                  for (final item in translationLanguages)
                    DropdownMenuItem(value: item.code, child: Text(item.name)),
                ],
                onChanged: (value) => runtime.setRoomLanguage(
                  room,
                  value == null || value.isEmpty ? null : value,
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _MainChatDetailsButton extends StatelessWidget {
  final VoidCallback onPressed;
  final String label;
  final IconData icon;
  final bool isActive;

  const _MainChatDetailsButton({
    required this.onPressed,
    required this.label,
    required this.icon,
    this.isActive = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final foregroundColor = isActive
        ? theme.colorScheme.onPrimaryContainer
        : theme.colorScheme.secondary;
    return Semantics(
      button: true,
      toggled: isActive,
      child: Material(
        color: isActive
            ? theme.colorScheme.primaryContainer
            : theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(AppConfig.borderRadius),
        child: InkWell(
          onTap: onPressed,
          borderRadius: BorderRadius.circular(AppConfig.borderRadius),
          child: Padding(
            padding: const EdgeInsets.symmetric(
              horizontal: 16.0,
              vertical: 8.0,
            ),
            child: Column(
              crossAxisAlignment: .center,
              mainAxisSize: .min,
              children: [
                Icon(icon, color: foregroundColor),
                SizedBox(
                  width: 64,
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: .ellipsis,
                    textAlign: .center,
                    style: TextStyle(color: foregroundColor),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
