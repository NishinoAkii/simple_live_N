// SemanticsReconciler (lib/app/semantics_fix.dart): what the Windows engine receives must always be
// one whole tree. The batches below are shaped like the ones logged from the app (2026-12-02): a
// Slider's value-indicator overlay node arrives one frame before the node that lists it, and is
// listed one frame later without its content. An engine model with the same rules as the engine's
// AXTree checks every batch that is passed on.
import 'dart:math';
import 'dart:typed_data';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:simple_live_app/app/semantics_fix.dart';

typedef Node = SemanticsNodeUpdate<String>;

/// content "v1" etc. tells which version of a node was sent
Node n(int id, List<int> children, [String content = "v1"]) =>
    Node(id, children, "$id:$content");

/// The engine's rules for one update (ui::AXTree as used by Flutter's AccessibilityBridge):
/// content for a node that is not in the tree afterwards is an error, and so is a child that is
/// new to the tree (or moved to another parent) without content in the same update.
class EngineModel {
  Map<int, List<int>> tree = {};
  final List<String> errors = [];

  void apply(List<Node> batch) {
    var data = {for (var node in batch) node.id: node.children};
    expect(data.length, batch.length, reason: "one update per node");
    var next = {...tree, ...data};
    var parents = <int, int>{};
    var reachable = <int>{0};
    var queue = [0];
    while (queue.isNotEmpty) {
      var id = queue.removeLast();
      var children = next[id] ?? const [];
      if (children.toSet().length != children.length) {
        errors.add("Node $id has duplicate child id");
        return;
      }
      for (var child in children) {
        if (!reachable.add(child)) {
          errors.add("Node $child would be reparented to $id");
          return;
        }
        parents[child] = id;
        queue.add(child);
      }
    }
    if (!next.containsKey(0)) {
      if (batch.isNotEmpty) {
        errors.add("Tree has no root.");
      }
      return;
    }
    var oldParents = <int, int>{};
    tree.forEach((id, children) {
      for (var child in children) {
        oldParents[child] = id;
      }
    });
    for (var id in data.keys) {
      if (!reachable.contains(id)) {
        errors.add("$id will not be in the tree and is not the new root");
        return;
      }
    }
    // a node that is new, or moved (the engine deletes it with everything under it and builds it
    // again), needs its content in this update; so does everything below such a node
    var rebuilt = <int>{};
    var order = [0];
    for (var i = 0; i < order.length; i++) {
      var id = order[i];
      var parent = parents[id];
      if (!tree.containsKey(id) ||
          oldParents[id] != parent ||
          (parent != null && rebuilt.contains(parent))) {
        rebuilt.add(id);
        if (!data.containsKey(id)) {
          errors.add("Nodes left pending by the update: $id");
          return;
        }
      }
      order.addAll(next[id] ?? const []);
    }
    tree = {for (var id in reachable) id: next[id] ?? const []};
  }
}

void main() {
  late SemanticsReconciler<String> fix;
  late EngineModel engine;

  /// one frame: what the framework sends -> what the engine gets (ids with content, sorted)
  List<String> frame(List<Node> batch) {
    var sent = fix.apply(batch);
    engine.apply(sent);
    expect(engine.errors, isEmpty);
    expect(fix.sentTree, engine.tree);
    return [for (var node in sent) node.payload]..sort();
  }

  setUp(() {
    fix = SemanticsReconciler();
    engine = EngineModel();
  });

  test('a whole tree goes through as it is', () {
    expect(
      frame([
        n(0, [1]),
        n(1, [2, 3]),
        n(2, []),
        n(3, [4]),
        n(4, []),
      ]),
      ["0:v1", "1:v1", "2:v1", "3:v1", "4:v1"],
    );
    // a later change of one node: only that node
    expect(frame([n(4, [], "v2")]), ["4:v2"]);
    expect(fix.lateSent, 0);
    expect(fix.detached, 0);
  });

  test('new page with a Slider: the overlay node waits for the node that lists it',
      () {
    frame([
      n(0, [1]),
      n(1, [72]),
      n(72, []),
    ]);
    // frame 1 of the new route: 101 (the Slider's value indicator) is in nobody's list.
    // The engine dropped this whole batch, 100 included
    expect(frame([n(1, [100]), n(100, []), n(101, [])]), ["100:v1", "1:v1"]);
    expect(fix.detached, 2, reason: "101 waits; 72 left the tree");
    // frame 2: the page arrives, 103 lists 101 and the framework sends no content for 101 again.
    // The engine kept an empty 101 here: the node the hit test crashed on
    expect(
      frame([
        n(100, [102], "v2"),
        n(102, [103]),
        n(103, [101, 170, 154]),
        n(170, []),
        n(154, []),
      ]),
      ["100:v2", "101:v1", "102:v1", "103:v1", "154:v1", "170:v1"],
    );
    expect(fix.lateSent, 1);
    expect(engine.tree[103], [101, 170, 154]);
  });

  test('popup with a Slider over a page: same two frames, one level down', () {
    frame([
      n(0, [1]),
      n(1, [100]),
      n(100, []),
    ]);
    expect(frame([n(1, [100], "v2"), n(191, [])]), ["1:v2"]);
    expect(
      frame([
        n(1, [100, 192], "v3"),
        n(192, [193, 191]),
        n(193, []),
      ]),
      ["191:v1", "192:v1", "193:v1", "1:v3"],
    );
  });

  test('a waiting node that changes meanwhile is sent with its latest content',
      () {
    frame([n(0, [1]), n(1, [])]);
    expect(frame([n(9, [], "v1")]), isEmpty);
    expect(frame([n(9, [], "v2")]), isEmpty);
    expect(frame([n(1, [9], "v2")]), ["1:v2", "9:v2"]);
  });

  test('a node nobody ever lists is never sent, and old ones are forgotten', () {
    fix = SemanticsReconciler(maxDetached: 3);
    frame([n(0, [1]), n(1, [])]);
    for (var id = 10; id < 16; id++) {
      expect(frame([n(id, [])]), isEmpty);
    }
    expect(fix.detached, 3);
    // 10, 11, 12 are forgotten: listing them now sends nothing for them
    expect(frame([n(1, [10, 11, 12, 13, 14, 15], "v2")]),
        ["13:v1", "14:v1", "15:v1", "1:v2"]);
    expect(engine.tree[1], [13, 14, 15]);
  });

  test('a listed child without content is left out until its content comes', () {
    frame([n(0, [1]), n(1, [])]);
    expect(frame([n(1, [5, 6], "v2"), n(6, [])]), ["1:v2", "6:v1"]);
    expect(engine.tree[1], [6]);
    // the content of 5 arrives alone: its parent is sent again, now with 5
    expect(frame([n(5, [])]), ["1:v2", "5:v1"]);
    expect(engine.tree[1], [5, 6]);
  });

  test('a subtree dropped by its parent and listed again later is sent again', () {
    frame([
      n(0, [1]),
      n(1, [2, 3]),
      n(2, [4]),
      n(3, []),
      n(4, []),
    ]);
    expect(frame([n(1, [3], "v2")]), ["1:v2"]);
    expect(engine.tree.containsKey(2), isFalse);
    expect(engine.tree.containsKey(4), isFalse);
    // the framework lists 2 again and sends only the parent
    expect(frame([n(1, [2, 3], "v3")]), ["1:v3", "2:v1", "4:v1"]);
    expect(fix.lateSent, 2);
  });

  test('a node that moves to another parent is sent again with what is under it',
      () {
    frame([
      n(0, [1, 2]),
      n(1, [3]),
      n(2, []),
      n(3, [4]),
      n(4, []),
    ]);
    // only the two parents are sent
    expect(frame([n(1, [], "v2"), n(2, [3], "v2")]),
        ["1:v2", "2:v2", "3:v1", "4:v1"]);
    expect(engine.tree[2], [3]);
    expect(engine.tree[1], isEmpty);
  });

  test('one parent per node, no duplicates, no cycles', () {
    frame([
      n(0, [1, 2]),
      n(1, [3, 3]),
      n(2, [3, 0, 2]),
      n(3, [1]),
    ]);
    expect(engine.tree, {
      0: [1, 2],
      1: [3],
      2: <int>[],
      3: <int>[],
    });
  });

  test('nothing is sent before the root node arrives', () {
    expect(frame([n(5, [6]), n(6, [])]), isEmpty);
    expect(frame([n(0, [5])]), ["0:v1", "5:v1", "6:v1"]);
  });

  test('a blank node is left out until it has something to say', () {
    // "blank" in this test: content marked "blank"
    fix = SemanticsReconciler(isBlank: (node) => node.payload.endsWith("blank"));
    // the Slider's value indicator: an empty node as large as the window, listed first
    expect(
      frame([
        n(0, [1], "blank"),
        n(1, [101, 5]),
        n(101, [], "blank"),
        n(5, []),
      ]),
      ["0:blank", "1:v1", "5:v1"],
      reason: "the root is never left out",
    );
    expect(engine.tree[1], [5]);
    // it gets content: its parent is sent again with it in the list
    expect(frame([n(101, [], "v2")]), ["101:v2", "1:v1"]);
    expect(engine.tree[1], [101, 5]);
    // blank again: gone from the engine's tree
    expect(frame([n(101, [], "blank")]), ["1:v1"]);
    expect(engine.tree.containsKey(101), isFalse);
  });

  test('which nodes count as blank', () {
    Map<Symbol, dynamic> node({
      int id = 101,
      List<int> children = const [],
      String label = "",
      String tooltip = "",
      int actions = 0,
      Object? flags,
      int platformViewId = -1,
    }) =>
        {
          #id: id,
          #flags: flags ?? SemanticsFlags.none,
          #actions: actions,
          #label: label,
          #value: "",
          #hint: "",
          #tooltip: tooltip,
          #identifier: "",
          #increasedValue: "",
          #decreasedValue: "",
          #linkUrl: "",
          #platformViewId: platformViewId,
          #scrollChildren: 0,
          #textSelectionBase: -1,
          #headingLevel: 0,
          #role: SemanticsRole.none,
          #hitTestBehavior: SemanticsHitTestBehavior.defer,
          #childrenInTraversalOrder: Int32List.fromList(children),
          #childrenInHitTestOrder: Int32List.fromList(children),
          #additionalActions: Int32List(0),
        };

    expect(SemanticsFix.isBlank(node()), isTrue);
    expect(SemanticsFix.isBlank(node(id: 0)), isFalse, reason: "the root");
    expect(SemanticsFix.isBlank(node(children: [7])), isFalse);
    expect(SemanticsFix.isBlank(node(label: "重试")), isFalse);
    expect(SemanticsFix.isBlank(node(tooltip: "返回")), isFalse);
    expect(SemanticsFix.isBlank(node(actions: SemanticsAction.tap.index)),
        isFalse);
    expect(
      SemanticsFix.isBlank(node(flags: SemanticsFlags(isButton: true))),
      isFalse,
    );
    expect(SemanticsFix.isBlank(node(platformViewId: 3)), isFalse);
    expect(
      SemanticsFix.isBlank(
          {...node(), #hitTestBehavior: SemanticsHitTestBehavior.opaque}),
      isFalse,
      reason: "it is there to take the hit tests",
    );
    expect(
      SemanticsFix.isBlank({...node(), #role: SemanticsRole.loadingSpinner}),
      isFalse,
    );
  });

  test('random frames: the engine never gets a broken update', () {
    for (var seed = 0; seed < 300; seed++) {
      var random = Random(seed);
      fix = SemanticsReconciler(maxDetached: 6);
      engine = EngineModel();
      // the framework's own idea of the tree, changed a little every frame and sent
      // in the careless ways seen in the logs: sometimes without a node's content,
      // sometimes content without any parent
      var children = <int, List<int>>{0: []};
      var nextId = 1;
      for (var step = 0; step < 40; step++) {
        var batch = <int>{};
        var ids = children.keys.toList();
        switch (random.nextInt(5)) {
          case 0: // a new node under some node, content maybe a frame early or missing
            var parent = ids[random.nextInt(ids.length)];
            var id = nextId++;
            children[id] = [];
            children[parent] = [...children[parent]!, id];
            if (random.nextBool()) batch.add(id);
            if (random.nextBool()) batch.add(parent);
          case 1: // a node is dropped from its parent
            var parent = ids[random.nextInt(ids.length)];
            if (children[parent]!.isNotEmpty) {
              children[parent] = children[parent]!.sublist(1);
              batch.add(parent);
            }
          case 2: // a node is listed by a second parent too
            var parent = ids[random.nextInt(ids.length)];
            var child = ids[random.nextInt(ids.length)];
            if (!children[parent]!.contains(child)) {
              children[parent] = [...children[parent]!, child];
              if (random.nextBool()) batch.add(parent);
            }
          case 3: // content of a random node, listed or not
            batch.add(ids[random.nextInt(ids.length)]);
          case 4: // an orphan
            var id = nextId++;
            children[id] = [];
            batch.add(id);
        }
        if (step == 0) batch.add(0);
        var sent = fix.apply([
          for (var id in batch) n(id, children[id]!, "s$step"),
        ]);
        engine.apply(sent);
        expect(engine.errors, isEmpty, reason: "seed $seed step $step");
        expect(fix.sentTree, engine.tree, reason: "seed $seed step $step");
      }
    }
  });
}
