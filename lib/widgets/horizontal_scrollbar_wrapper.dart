import 'package:flutter/material.dart';

/// Envolve conteúdo largo (como DataTable ou Row de filtros) com uma barra de
/// rolagem horizontal sempre visível e interativa na parte inferior.
class HorizontalScrollbarWrapper extends StatefulWidget {
  final Widget child;
  final EdgeInsetsGeometry padding;

  const HorizontalScrollbarWrapper({
    super.key,
    required this.child,
    this.padding = const EdgeInsets.only(bottom: 12),
  });

  @override
  State<HorizontalScrollbarWrapper> createState() =>
      _HorizontalScrollbarWrapperState();
}

class _HorizontalScrollbarWrapperState
    extends State<HorizontalScrollbarWrapper> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
      controller: _controller,
      thumbVisibility: true,
      trackVisibility: true,
      interactive: true,
      thickness: 10,
      radius: const Radius.circular(6),
      child: SingleChildScrollView(
        controller: _controller,
        scrollDirection: Axis.horizontal,
        padding: widget.padding,
        child: widget.child,
      ),
    );
  }
}

/// Variante com builder para ListView.separated / ListView.builder horizontais.
class HorizontalScrollbarBuilder extends StatefulWidget {
  final Widget Function(BuildContext context, ScrollController controller)
      builder;

  const HorizontalScrollbarBuilder({
    super.key,
    required this.builder,
  });

  @override
  State<HorizontalScrollbarBuilder> createState() =>
      _HorizontalScrollbarBuilderState();
}

class _HorizontalScrollbarBuilderState extends State<HorizontalScrollbarBuilder> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scrollbar(
      controller: _controller,
      thumbVisibility: true,
      trackVisibility: true,
      interactive: true,
      thickness: 9,
      radius: const Radius.circular(6),
      child: Padding(
        padding: const EdgeInsets.only(bottom: 12),
        child: widget.builder(context, _controller),
      ),
    );
  }
}
