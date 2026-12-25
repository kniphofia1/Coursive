abstract final class DeepLinkGate {
  static bool ready = false;
  static void pause() => ready = false;
}
