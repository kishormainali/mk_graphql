import 'package:flutter_bloc/flutter_bloc.dart';
import 'package:injectable/injectable.dart';
import 'package:mk_graphql/mk_graphql.dart';
import 'package:example/graphql/generated/anime.gql.dart';

import '../../shared/load_problem.dart';
import '../hidden_genres.dart';
import 'anime_list_event.dart';
import 'anime_list_state.dart';

export 'anime_list_event.dart';
export 'anime_list_state.dart';

@injectable
class AnimeListBloc extends Bloc<AnimeListEvent, AnimeListState> {
  final GraphQLClient _client;

  late final GraphQLPaginator<
    GetAnimePageModel,
    GetAnimePageVars,
    GetAnimePagePageMediaModel
  >
  _paginator;

  Future<void> _queue = Future.value();
  int _latest = 0;

  AnimeListBloc(this._client) : super(const AnimeListState()) {
    _initPaginator();

    on<AnimeListStarted>(_onStarted);
    on<AnimeListFetchNext>(_onFetchNext);
    on<AnimeListRefreshed>(_onRefreshed);
    on<AnimeListSearchChanged>(_onSearchChanged);
    on<AnimeListGenreChanged>(_onGenreChanged);
    on<AnimeListSortChanged>(_onSortChanged);
  }

  void _initPaginator() {
    _paginator =
        GraphQLPaginator<
          GetAnimePageModel,
          GetAnimePageVars,
          GetAnimePagePageMediaModel
        >.page(
          client: _client,
          initialRequest: GetAnimePageReq(variables: _filters),
          getItems: (data) =>
              data.page?.media
                  ?.whereType<GetAnimePagePageMediaModel>()
                  .toList() ??
              [],
          updatePage: (vars, nextPage) => vars.copyWith(page: nextPage),
          initialPage: 1,
          pageSize: 20,
          getPage: (data) => data.page?.pageInfo?.currentPage,
          hasNextPage: (data) => data.page?.pageInfo?.hasNextPage ?? false,
        );
  }

  /// Page 1 of what the user is looking for right now.
  GetAnimePageVars get _filters => GetAnimePageVars(
    page: 1,
    perPage: 20,
    search: state.searchQuery.trim().isEmpty ? null : state.searchQuery.trim(),
    genre: state.selectedGenre,
    sort: [state.currentSort],
  );

  /// Runs loads one after another and skips any that a newer one replaced. The
  /// paginator shows whichever reply arrives last, so with two in flight an old
  /// search could end up on screen.
  Future<void> _load(Future<void> Function() load) {
    final ticket = ++_latest;
    return _queue = _queue.then((_) async {
      if (ticket == _latest) await load();
    });
  }

  /// Shows the saved copy at once if there is one, then brings it up to date.
  Future<void> _showResults() => _load(() async {
    final ticket = _latest;
    final request = GetAnimePageReq(variables: _filters);
    final isSaved = _client.cache.writtenAt(request) != null;
    await _paginator.applyVariables(
      _filters,
      fetchPolicy: FetchPolicy.cacheFirst,
    );
    if (isSaved && ticket == _latest) await _fetchFirstPage();
  });

  /// Keeps the current items on screen until the new ones are here.
  Future<void> _fetchFirstPage() => _paginator.applyVariables(
    _filters,
    clearItems: false,
    fetchPolicy: FetchPolicy.networkOnly,
  );

  Future<void> _loadGenres(Emitter<AnimeListState> emit) async {
    try {
      final data = await _client.getGenres();
      final genres = [
        for (final genre in data.genreCollection ?? const <String?>[])
          if (genre != null && !hiddenGenres.contains(genre)) genre,
      ];
      emit(state.copyWith(availableGenres: genres, isLoadingGenres: false));
    } catch (_) {
      // The list works without the chips; refreshing tries again.
      emit(state.copyWith(isLoadingGenres: false));
    }
  }

  Future<void> _onStarted(
    AnimeListStarted event,
    Emitter<AnimeListState> emit,
  ) async {
    // Stream paginator states directly into bloc state via emit.forEach.
    final states = emit.forEach<PaginationState<GetAnimePagePageMediaModel>>(
      _paginator.stream,
      onData: (pState) => state.copyWith(
        items: pState.items,
        isLoading: pState.isLoading,
        isLoadingMore: pState.isLoadingMore,
        hasMore: pState.hasMore,
        errorMessage: pState.error == null ? null : problemText(pState.error),
      ),
    );
    await Future.wait([states, _loadGenres(emit), _showResults()]);
  }

  Future<void> _onFetchNext(
    AnimeListFetchNext event,
    Emitter<AnimeListState> emit,
  ) async {
    if (!_paginator.hasMore ||
        _paginator.isLoading ||
        _paginator.isLoadingMore) {
      return;
    }
    await _load(_paginator.loadNext);
  }

  Future<void> _onRefreshed(
    AnimeListRefreshed event,
    Emitter<AnimeListState> emit,
  ) => Future.wait([
    _load(_fetchFirstPage),
    if (state.availableGenres.isEmpty) _loadGenres(emit),
  ]);

  Future<void> _onSearchChanged(
    AnimeListSearchChanged event,
    Emitter<AnimeListState> emit,
  ) {
    emit(state.copyWith(searchQuery: event.query));
    return _showResults();
  }

  Future<void> _onGenreChanged(
    AnimeListGenreChanged event,
    Emitter<AnimeListState> emit,
  ) {
    emit(state.copyWith(selectedGenre: event.genre));
    return _showResults();
  }

  Future<void> _onSortChanged(
    AnimeListSortChanged event,
    Emitter<AnimeListState> emit,
  ) {
    emit(state.copyWith(currentSort: event.sort));
    return _showResults();
  }

  @override
  Future<void> close() {
    _paginator.dispose();
    return super.close();
  }
}
