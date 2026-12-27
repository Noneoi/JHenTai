import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:get/get.dart';
import 'package:jhentai/src/extension/get_logic_extension.dart';
import 'package:jhentai/src/widget/fade_slide_widget.dart';

import 'eh_wheel_speed_controller.dart';

class GroupedListLogic extends GetxController {}

class GroupedList<G, E> extends StatefulWidget {
  final Map<G, bool> groups;
  final List<E> elements;

  final G Function(E element) elementGroup;
  final String Function(G group) groupUniqueKey;
  final String Function(E element) elementUniqueKey;
  final Widget Function(BuildContext context, G group, bool isOpen) groupBuilder;
  final Widget Function(BuildContext context, G group, E element, bool isOpen) elementBuilder;

  final int maxGalleryNum4Animation;

  final ScrollController? scrollController;

  final GroupedListController? controller;

  const GroupedList({
    Key? key,
    required this.groups,
    required this.elements,
    required this.elementGroup,
    required this.elementUniqueKey,
    required this.groupUniqueKey,
    required this.groupBuilder,
    required this.elementBuilder,
    required this.maxGalleryNum4Animation,
    this.scrollController,
    this.controller,
  }) : super(key: key);

  @override
  State<GroupedList<G, E>> createState() => _GroupedListState<G, E>();
}

class _GroupedListState<G, E> extends State<GroupedList<G, E>> {
  final logic = GroupedListLogic();
  late final ScrollController scrollController;
  late final GroupedListController controller;
  late Map<G, bool> _groups;
  final Map<String, Completer<void>> _deletingElements = {};

  @override
  void initState() {
    super.initState();

    _groups = Map.of(widget.groups);
    scrollController = widget.scrollController ?? ScrollController();
    controller = widget.controller ?? GroupedListController<G, E>();
    controller.attach(this);
  }

  @override
  void dispose() {
    logic.dispose();
    controller.detach();
    super.dispose();
  }

  @override
  void didUpdateWidget(covariant GroupedList<G, E> oldWidget) {
    super.didUpdateWidget(oldWidget);
    _groups = Map.of(widget.groups);
  }

  @override
  Widget build(BuildContext context) {
    // Keep each sliver's snapshot intact while rows animate out.
    final grouped = widget.elements.groupListsBy(widget.elementGroup);
    final slivers = <Widget>[];
    for (final group in _groups.keys) {
      slivers.add(SliverToBoxAdapter(child: _buildGroup(group, context)));
      final elements = grouped[group];
      if (elements != null) {
        final animate = elements.length <= widget.maxGalleryNum4Animation;
        slivers.add(SliverList.builder(
          itemCount: elements.length,
          itemBuilder: (context, index) => _buildElement(context, elements[index], group, animate),
        ));
      }
    }

    return EHWheelSpeedController(
      controller: scrollController,
      child: CustomScrollView(
        controller: scrollController,
        scrollCacheExtent: const ScrollCacheExtent.pixels(200),
        slivers: slivers,
      ),
    );
  }

  GetBuilder<GroupedListLogic> _buildGroup(G group, BuildContext context) {
    return GetBuilder<GroupedListLogic>(
      id: 'group::${widget.groupUniqueKey(group)}',
      global: false,
      init: logic,
      builder: (_) {
        bool isOpen = _groups[group] ?? false;
        return widget.groupBuilder(context, group, isOpen);
      },
    );
  }

  Widget _buildElement(BuildContext context, E element, G group, bool enableAnimation) {
    final elementKey = widget.elementUniqueKey(element);
    return GetBuilder<GroupedListLogic>(
      id: 'group::${widget.groupUniqueKey(group)}',
      global: false,
      init: logic,
      builder: (_) {
        return GetBuilder<GroupedListLogic>(
          id: 'element::$elementKey',
          global: false,
          init: logic,
          builder: (_) {
            bool isOpen = _groups[group] ?? false;
            return FadeSlideWidget(
              key: ValueKey(elementKey),
              show: isOpen && !_deletingElements.containsKey(elementKey),
              enableOpacityTransition: enableAnimation,
              enableSlideTransition: enableAnimation,
              child: widget.elementBuilder(context, group, element, isOpen),
              afterAnimation: (bool show, bool isInit) {
                if (!show && !isInit) {
                  _deletingElements.remove(elementKey)?.complete();
                }
              },
            );
          },
        );
      },
    );
  }

  Future<void> removeElement(E element) {
    Completer<void> completer = Completer();
    String elementKey = widget.elementUniqueKey(element);
    _deletingElements[elementKey] = completer;

    logic.update(['element::$elementKey']);
    return completer.future;
  }

  void toggleGroup(G group) {
    if (!_groups.containsKey(group)) {
      return;
    }
    _groups[group] = !_groups[group]!;
    logic.updateSafely(['group::${widget.groupUniqueKey(group)}']);
  }
}

class GroupedListController<G, E> {
  bool get isAttached => _groupedListState != null;

  _GroupedListState<G, E>? _groupedListState;

  void attach(_GroupedListState<G, E> state) {
    assert(_groupedListState == null);

    _groupedListState = state;
  }

  void detach() {
    assert(_groupedListState != null);

    _groupedListState = null;
  }

  Future<void> removeElement(E element) {
    assert(isAttached);

    return _groupedListState!.removeElement(element);
  }

  void toggleGroup(G group) {
    assert(isAttached);

    return _groupedListState!.toggleGroup(group);
  }
}
