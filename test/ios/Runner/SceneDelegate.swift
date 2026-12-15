import Flutter
import UIKit

final class SceneDelegate: FlutterSceneDelegate {
  override func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    for context in connectionOptions.urlContexts {
      (UIApplication.shared.delegate as? AppDelegate)?.handleIncomingUrl(context.url)
    }
  }

  override func scene(_ scene: UIScene, openURLContexts URLContexts: Set<UIOpenURLContext>) {
    var handled = false
    for context in URLContexts {
      if (UIApplication.shared.delegate as? AppDelegate)?.handleIncomingUrl(context.url) == true {
        handled = true
      }
    }
    if !handled {
      super.scene(scene, openURLContexts: URLContexts)
    }
  }
}
