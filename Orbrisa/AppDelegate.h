//
//  AppDelegate.h
//  Orbrisa
//
//  Created by Steven Troughton-Smith on 20/09/2015.
//  Improved by Jip van Akker on 14/10/2015 through 10/01/2019
//

#import <UIKit/UIKit.h>

@interface AppDelegate : UIResponder <UIApplicationDelegate>

@property (strong, nonatomic) UIWindow *window;

/// Writes the cookies to the preferences (also done on background and terminate). Called before the app
/// quits itself, because exit() skips applicationWillTerminate:.
- (void)saveCookiesToDefaults;


@end

