#import "GeneratedPluginRegistrant.h"
#import <Flutter/Flutter.h>

// FlutterSceneDelegate implements these UIScene callbacks but does not
// declare them in its public header; declaring them here lets the Swift
// SceneDelegate override them and still call super.
@interface FlutterSceneDelegate (LinkForwarding)
- (void)scene:(UIScene *)scene
    willConnectToSession:(UISceneSession *)session
                 options:(UISceneConnectionOptions *)connectionOptions;
- (void)scene:(UIScene *)scene
    openURLContexts:(NSSet<UIOpenURLContext *> *)URLContexts;
- (void)scene:(UIScene *)scene continueUserActivity:(NSUserActivity *)userActivity;
@end
