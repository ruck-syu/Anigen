import 'package:flutter/material.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/theme.dart';
import 'package:anigen/tv/screens/tv_title_screen.dart';
import 'package:anigen/tv/tv_theme.dart';
import 'package:anigen/tv/widgets/tv_button.dart';
import 'package:anigen/tv/widgets/tv_poster_card.dart';
import 'package:anigen/tv/widgets/tv_row.dart';

void openTvTitle(BuildContext context, LibraryTitle title) {
  Navigator.of(
    context,
  ).push(MaterialPageRoute(builder: (_) => TvTitleScreen(title: title)));
}

TvRow posterRow({
  required String id,
  required List<LibraryTitle> titles,
  String? heading,
  List<HistoryEntry>? history,
  int? columns,
  ValueChanged<int>? onFocused,
  ValueChanged<LibraryTitle>? onSelect,
  String? Function(LibraryTitle)? banner,
}) => TvRow(
  id: id,
  title: heading,
  count: titles.length,
  itemKey: (i) => titles[i].animeId ?? titles[i].anilistId ?? titles[i].key,
  itemAspectRatio: history == null
      ? TvPosterCard.portraitRatio
      : TvPosterCard.landscapeRatio,
  itemWidth: columns == null
      ? (context) {
          final width = (MediaQuery.sizeOf(context).height * .25).clamp(
            120.0,
            162.0,
          );
          return history == null ? width : width * 2;
        }
      : null,
  columns: columns,
  onFocused: onFocused,
  itemBuilder: (context, index, node) {
    final title = titles[index];
    return TvPosterCard(
      title: title,
      history: history?[index],
      banner: banner?.call(title),
      focusNode: node,
      onSelect: () {
        onSelect?.call(title);
        openTvTitle(context, title);
      },
    );
  },
);

TvRow retryRow(String message, VoidCallback retry) => TvRow(
  id: 'retry',
  title: message,
  count: 1,
  itemBuilder: (_, _, node) => TvButton(
    label: 'Retry',
    icon: Icons.refresh_rounded,
    focusNode: node,
    onSelect: retry,
  ),
);

/// The grid adjusts the number of posters instead of stretching the last row.
int posterColumns(BuildContext context, {bool landscape = false}) {
  // The first card starts one gutter after the rail. Each additional card
  // needs its own gutter, so count the leading gutter in the stride.
  final width =
      MediaQuery.sizeOf(context).width - TvStyle.railWidth - TvStyle.horizontal;
  return (width / (landscape ? 260 : 150)).floor().clamp(1, 10);
}

class TvSectionPage extends StatelessWidget {
  const TvSectionPage({super.key, required this.title, required this.child});
  final String title;
  final Widget child;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(
      top: TvStyle.vertical,
      right: TvStyle.rowInset,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.only(left: TvStyle.gutter, bottom: 8),
          child: Text(title, style: Theme.of(context).textTheme.headlineMedium),
        ),
        Expanded(child: child),
      ],
    ),
  );
}

class TvSkeleton extends StatelessWidget {
  const TvSkeleton({super.key});
  @override
  Widget build(BuildContext context) => Row(
    spacing: TvStyle.gutter,
    children: [
      for (var i = 0; i < 5; i++)
        const Expanded(
          child: AspectRatio(
            aspectRatio: TvPosterCard.portraitRatio,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: panel,
                borderRadius: TvStyle.radius,
              ),
            ),
          ),
        ),
    ],
  );
}
