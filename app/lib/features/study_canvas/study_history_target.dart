import 'study_card.dart';
import 'study_content.dart';
import 'study_ink.dart';
import 'ink_beautify.dart';
import 'study_plugin_objects.dart';

abstract interface class StudyHistoryTarget {
  InkReview get review;
  String get activeLayer;
  set activeLayer(String value);
  List<StudyLayer> get layers;
  set layers(List<StudyLayer> value);
  List<StudyCard> get cards;
  set cards(List<StudyCard> value);
  StudyCard? cardById(String id);
  List<StudyStroke> get strokes;
  set strokes(List<StudyStroke> value);
  List<StudyStroke> get committedInk;
  StudyStroke? strokeById(String id);
  int strokeSlot(String id);
  List<StudyConnection> get connections;
  set connections(List<StudyConnection> value);
  int connectionSlot(String id);
  StudyConnection? connectionById(String id);
  List<StudyPluginObject> get pluginObjects;
  set pluginObjects(List<StudyPluginObject> value);
  int get pluginRevision;
  set pluginRevision(int value);
  void changed();
}
