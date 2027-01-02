import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../chat/chat_store.dart';
import '../../chat/models.dart';
import '../../demo/demo_image.dart';
import '../../link/node_link.dart';
import '../../media/image_shrink.dart';
import '../../media/thumbnail_encoder_native.dart';
import '../../profile/avatar_code.dart';
import '../../profile/profile_service.dart';
import '../../protocol/payloads.dart' show maxBioBytes;
import '../../theme/app_colors.dart';
import '../../theme/app_haptics.dart';
import '../../theme/app_icons.dart';
import '../../theme/app_sizes.dart';
import '../routes.dart';
import '../widgets/avatar_art.dart';
import '../widgets/composer.dart' show Utf8LengthLimitingFormatter;
import '../widgets/empty_state.dart';
import '../widgets/glass.dart';
import '../widgets/mascot_view.dart';
import '../widgets/person_avatar.dart';
import '../widgets/screen_header.dart';
import 'my_code_screen.dart';

/// Build your avatar, pick a picture, write a bio (DECISIONS #93). Saved when
/// you leave; people who scanned your code get it when they're near.
class MyProfileScreen extends StatefulWidget {
  const MyProfileScreen({super.key});

  @override
  State<MyProfileScreen> createState() => _MyProfileScreenState();
}

class _MyProfileScreenState extends State<MyProfileScreen> {
  late final ProfileService _profiles = context.read<ProfileService>();
  late final _bio = TextEditingController(text: _profiles.bio);
  late AvatarCode _avatar = _profiles.avatar;
  bool _built = false;
  bool _busy = false;

  @override
  void dispose() {
    // Saved once, on leaving: every change costs others a packet.
    final profiles = _profiles;
    final bio = _bio.text;
    final avatar = _built ? _avatar : null;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      profiles.setBio(bio);
      if (avatar != null) profiles.setAvatar(avatar);
    });
    _bio.dispose();
    super.dispose();
  }

  void _toast(String s) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(s)));

  Future<void> _pick() async {
    final encoder = platformThumbnailEncoder();
    final demo = context.read<NodeLink>().isDemo;
    final nav = Navigator.of(context);
    void useDemo() => _profiles.setPicture(
      Thumbnail(
        bytes: demoThumbnail,
        width: demoThumbnailWidth,
        height: demoThumbnailHeight,
      ),
    );
    if (encoder == null) {
      demo ? useDemo() : _toast('Choosing a photo works in the phone app');
      return;
    }
    setState(() => _busy = true);
    try {
      final photo = await pickPhoto();
      if (photo == null || !mounted) return;
      final cropped = await nav.push(
        slideRoute<Uint8List>(CropScreen(photo: photo)),
      );
      if (cropped == null) return;
      final t = await ImageShrinker(encoder).shrink(cropped);
      if (!mounted) return;
      if (t == null) {
        _toast("That photo can't be made small enough. Try a simpler one.");
      } else {
        AppHaptics.selection();
        _profiles.setPicture(t);
      }
    } on PlatformException {
      if (mounted) _toast("Couldn't open that photo");
    } on MissingPluginException {
      if (demo) useDemo();
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final profiles = context.watch<ProfileService>();
    final me = context.watch<ChatStore>().me;
    final hasPicture = profiles.picture != null;
    final used = utf8.encode(_bio.text.trim()).length;
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(title: 'My profile'),
            Expanded(
              child: ListView(
                padding: const EdgeInsets.all(AppSizes.pagePadding),
                children: [
                  Center(
                    child: hasPicture
                        ? PersonAvatar(
                            userId: me.userId,
                            size: AppSizes.avatarProfile,
                          )
                        : Semantics(
                            image: true,
                            label: 'Your avatar: ${_avatar.description}',
                            child: AvatarArt(
                              avatar: _avatar,
                              size: AppSizes.avatarProfile,
                            ),
                          ),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    me.nickname,
                    textAlign: TextAlign.center,
                    style: text.titleLarge,
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: AppSizes.gap,
                    children: [
                      OutlinedButton.icon(
                        onPressed: _busy ? null : _pick,
                        icon: Icon(AppIcons.image, size: AppSizes.iconDense),
                        label: Text(
                          hasPicture ? 'Change picture' : 'Choose a picture',
                        ),
                      ),
                      if (hasPicture)
                        TextButton(
                          onPressed: () {
                            AppHaptics.selection();
                            profiles.setPicture(null);
                          },
                          child: const Text('Remove picture'),
                        ),
                    ],
                  ),
                  const SizedBox(height: AppSizes.gapLarge),
                  TextField(
                    controller: _bio,
                    maxLines: 2,
                    minLines: 1,
                    inputFormatters: [
                      FilteringTextInputFormatter.singleLineFormatter,
                      Utf8LengthLimitingFormatter(maxBioBytes),
                    ],
                    decoration: InputDecoration(
                      labelText: 'Bio',
                      hintText: 'Always at the front row',
                      counterText: '$used/$maxBioBytes',
                      helperText: 'Emoji count as about 4',
                    ),
                    onChanged: (_) => setState(() {}),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text(
                    'Only people who scan your QR code get your picture and '
                    'bio. Changes reach them when they are near, at most once '
                    'an hour.',
                    style: text.bodyMedium?.copyWith(
                      color: AppColors.textSecondary,
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () => Navigator.of(context).push(
                      slideRoute<void>(const MyCodeScreen()),
                    ),
                    icon: Icon(AppIcons.qrCode, size: AppSizes.iconDense),
                    label: const Text('Show my code'),
                  ),
                  const SizedBox(height: AppSizes.gap),
                  Text('Avatar', style: text.titleMedium),
                  if (hasPicture)
                    Text(
                      'Your picture shows instead, but this is who hangs out '
                      "on your friends' profile pages.",
                      style: text.bodyMedium?.copyWith(
                        color: AppColors.textSecondary,
                      ),
                    ),
                  const SizedBox(height: AppSizes.gap),
                  AvatarBuilder(
                    avatar: _avatar,
                    onChanged: (a) => setState(() {
                      _avatar = a;
                      _built = true;
                    }),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Four rows to pick from: character, color, face, accessory.
class AvatarBuilder extends StatelessWidget {
  const AvatarBuilder({
    super.key,
    required this.avatar,
    required this.onChanged,
  });
  final AvatarCode avatar;
  final ValueChanged<AvatarCode> onChanged;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    Widget row(
      String title,
      int count,
      int current,
      String Function(int) name,
      AvatarCode Function(int) make,
    ) => Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: text.labelLarge?.copyWith(color: AppColors.textSecondary),
        ),
        const SizedBox(height: 4),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              for (var i = 0; i < count; i++)
                Semantics(
                  button: true,
                  selected: i == current,
                  label: '$title: ${name(i)}',
                  child: GestureDetector(
                    onTap: () {
                      AppHaptics.selection();
                      onChanged(make(i));
                    },
                    child: Container(
                      margin: const EdgeInsets.only(right: AppSizes.gap),
                      padding: const EdgeInsets.all(3),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        border: Border.all(
                          color: i == current
                              ? AppColors.accent
                              : AppColors.transparent,
                          width: 3,
                        ),
                      ),
                      child: AvatarArt(
                        avatar: make(i),
                        size: AppSizes.avatarPicker,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        ),
        const SizedBox(height: AppSizes.gapLarge),
      ],
    );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        row(
          'Character',
          AvatarCode.characters.length,
          avatar.character,
          (i) => AvatarCode.characters[i],
          (i) => avatar.copyWith(character: i),
        ),
        row(
          'Color',
          AvatarCode.colors,
          avatar.color,
          (i) => '${i + 1}',
          (i) => avatar.copyWith(color: i),
        ),
        row(
          'Face',
          AvatarCode.faces.length,
          avatar.face,
          (i) => AvatarCode.faces[i],
          (i) => avatar.copyWith(face: i),
        ),
        row(
          'Accessory',
          AvatarCode.accessories.length,
          avatar.accessory,
          (i) => AvatarCode.accessories[i],
          (i) => avatar.copyWith(accessory: i),
        ),
      ],
    );
  }
}

/// A picture for a group chat, only on this phone.
Future<void> pickRoomAvatar(BuildContext context, Conversation room) async {
  final store = context.read<ChatStore>();
  var avatar = room.avatar == null
      ? AvatarCode.fromUserId(room.roomTag ?? 0)
      : AvatarCode.of(room.avatar!);
  await showGlassSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheet) {
      final text = Theme.of(sheet).textTheme;
      return StatefulBuilder(
        builder: (sheet, setState) => SafeArea(
          child: SingleChildScrollView(
            padding: const EdgeInsets.symmetric(
              horizontal: AppSizes.pagePadding,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Picture for ${room.title}', style: text.titleLarge),
                const SizedBox(height: AppSizes.gap),
                Center(
                  child: AvatarArt(
                    avatar: avatar,
                    size: AppSizes.avatarPinned,
                  ),
                ),
                AvatarBuilder(
                  avatar: avatar,
                  onChanged: (a) => setState(() => avatar = a),
                ),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    if (room.avatar != null)
                      TextButton(
                        onPressed: () {
                          store.setRoomAvatar(room.id, null);
                          Navigator.of(sheet).pop();
                        },
                        child: const Text('Use the icon'),
                      ),
                    const SizedBox(width: AppSizes.gap),
                    FilledButton(
                      onPressed: () {
                        AppHaptics.selection();
                        store.setRoomAvatar(room.id, avatar.code);
                        Navigator.of(sheet).pop();
                      },
                      child: const Text('Save'),
                    ),
                  ],
                ),
                const SizedBox(height: AppSizes.gapLarge),
              ],
            ),
          ),
        ),
      );
    },
  );
}

/// Move and zoom a photo inside the circle. Returns the square around it as a
/// PNG.
class CropScreen extends StatefulWidget {
  const CropScreen({super.key, required this.photo});
  final Uint8List photo;

  @override
  State<CropScreen> createState() => _CropScreenState();
}

class _CropScreenState extends State<CropScreen> {
  final _area = GlobalKey();
  final _move = TransformationController();
  bool _broken = false;

  /// Width / height of the photo, once it's decoded.
  double? _aspect;
  bool _centered = false;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  @override
  void dispose() {
    _move.dispose();
    super.dispose();
  }

  Future<void> _measure() async {
    try {
      final codec = await ui.instantiateImageCodec(
        widget.photo,
        targetWidth: 200, // only its shape matters here
      );
      final frame = await codec.getNextFrame();
      final a = frame.image.width / frame.image.height;
      frame.image.dispose();
      codec.dispose();
      if (mounted) setState(() => _aspect = a);
    } catch (_) {
      if (mounted) setState(() => _broken = true);
    }
  }

  /// The photo with its short side as wide as the square, so all of it can
  /// be moved into the circle.
  Widget _photo(double side) {
    final a = _aspect!;
    final w = a >= 1 ? side * a : side;
    final h = a >= 1 ? side : side / a;
    if (!_centered) {
      _centered = true;
      _move.value = Matrix4.translationValues(
        (side - w) / 2,
        (side - h) / 2,
        0,
      );
    }
    return InteractiveViewer(
      transformationController: _move,
      constrained: false,
      minScale: 1,
      maxScale: 6,
      child: Image.memory(widget.photo, width: w, height: h, fit: BoxFit.fill),
    );
  }

  /// Bigger than the 64 px it ends up as, so the shrinking looks smooth.
  static const _outputSide = 256.0;

  bool _saving = false;

  Future<void> _use() async {
    setState(() => _saving = true);
    final nav = Navigator.of(context);
    final route = ModalRoute.of(context);
    final box =
        _area.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final image = await box.toImage(pixelRatio: _outputSide / box.size.width);
    final data = await image.toByteData(format: ui.ImageByteFormat.png);
    image.dispose();
    // Back was pressed meanwhile: don't close another screen.
    if (route?.isCurrent ?? false) nav.pop(data?.buffer.asUint8List());
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ScreenHeader(
              title: 'Move and zoom',
              subtitle: 'What is inside the circle shows',
            ),
            Expanded(
              child: Center(
                child: Padding(
                  padding: const EdgeInsets.all(AppSizes.pagePadding),
                  child: AspectRatio(
                    aspectRatio: 1,
                    child: Stack(
                      children: [
                        RepaintBoundary(
                          key: _area,
                          child: ClipRect(
                            child: _broken
                                ? const Center(
                                    child: EmptyState(
                                      compact: true,
                                      illustration: MascotView(
                                        pose: MascotPose.lost,
                                      ),
                                      title: "Couldn't open that photo",
                                    ),
                                  )
                                : _aspect == null
                                ? const SizedBox.expand()
                                : LayoutBuilder(
                                    builder: (_, box) => _photo(box.maxWidth),
                                  ),
                          ),
                        ),
                        // Not in the picture itself: only a guide.
                        Positioned.fill(
                          child: IgnorePointer(
                            child: CustomPaint(painter: _CirclePainter()),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(AppSizes.pagePadding),
              child: FilledButton(
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(AppSizes.minTapTarget),
                ),
                onPressed: _broken || _saving || _aspect == null ? null : _use,
                child: const Text('Use this picture'),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _CirclePainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final all = Offset.zero & size;
    canvas
      ..drawPath(
        Path()
          ..fillType = PathFillType.evenOdd
          ..addRect(all)
          ..addOval(all.deflate(2)),
        Paint()..color = AppColors.scrim,
      )
      ..drawOval(
        all.deflate(2),
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..color = AppColors.accent,
      );
  }

  @override
  bool shouldRepaint(_CirclePainter old) => false;
}
