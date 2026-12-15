import 'package:flutter/material.dart';
import 'package:anigen/services/library_store.dart';
import 'package:anigen/tv/widgets/tv_button.dart';
import 'package:anigen/tv/widgets/tv_catalogue.dart';
import 'package:anigen/tv/widgets/tv_row.dart';

class TvLibraryScreen extends StatelessWidget {
  const TvLibraryScreen({super.key, required this.onBrowse});
  final VoidCallback onBrowse;

  @override
  Widget build(BuildContext context) {
    final library = LibraryStore.instance;
    return TvSectionPage(
      title: 'My List',
      child: ListenableBuilder(
        listenable: whileTvVisible(context, library),
        builder: (context, _) {
          final history = library.continueWatching;
          final saved = library.favourites;
          return TvRows(
            rows: [
              posterRow(
                id: 'history',
                heading: 'Continue Watching',
                titles: [for (final entry in history) entry.title],
                history: history,
                columns: posterColumns(context, landscape: true),
              ),
              posterRow(
                id: 'saved',
                heading: 'Saved titles',
                titles: saved,
                columns: posterColumns(context),
              ),
              if (saved.isEmpty)
                TvRow(
                  id: 'browse',
                  title: 'Save a title to find it here',
                  count: 1,
                  itemBuilder: (_, _, node) => TvButton(
                    label: 'Browse anime',
                    icon: Icons.explore_outlined,
                    focusNode: node,
                    onSelect: onBrowse,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
