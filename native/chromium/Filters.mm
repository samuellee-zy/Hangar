#import "Filters.h"
#import <JavaScriptCore/JavaScriptCore.h>

@implementation HGFilterRules {
  JSValue *_rules;
  NSURL *_script;
  NSString *_pendingList;
}
- (BOOL)prepare {
  if (!_pendingList)
    return _rules != nil;
  NSString *list = _pendingList;
  _pendingList = nil;
  NSString *source = [NSString stringWithContentsOfURL:_script encoding:NSUTF8StringEncoding error:nil];
  if (!source)
    return NO;
  JSContext *context = [[JSContext alloc] init];
  [context evaluateScript:source withSourceURL:_script];
  JSValue *compiler = context[@"HangarFilters"];
  if (context.exception || !compiler.isObject || !compiler[@"compile"].isObject)
    return NO;
  JSValue *compiled = [compiler invokeMethod:@"compile" withArguments:@[ list ]];
  if (!context.exception && compiled.isObject && !compiled.isNull)
    _rules = compiled;
  return _rules != nil;
}
- (instancetype)initWithList:(NSString *)list deferred:(BOOL)deferred error:(NSError **)error {
  if (!(self = [super init]))
    return nil;
  _script = [NSBundle.mainBundle URLForResource:@"filters" withExtension:@"js"];
  if (_script && list.length <= 16 * 1024 * 1024) {
    _pendingList = [list copy];
    if (deferred || [self prepare])
      return self;
  }
  if (error)
    *error = [NSError errorWithDomain:@"HangarFilterRules"
                                 code:1
                             userInfo:@{
                               NSLocalizedDescriptionKey :
                                   @"The Chromium blocker needs an Adblock "
                                   @"Plus filter list under 16 MB."
                             }];
  return nil;
}
- (BOOL)blocks:(NSString *)url source:(NSString *)source type:(NSString *)type {
  @synchronized(self) {
    if (![self prepare]) return YES;
    return [[_rules invokeMethod:@"blocks"
                   withArguments:@[ url, source, type ]] toBool];
  }
}
- (NSString *)stylesForURL:(NSString *)url {
  @synchronized(self) {
    if (![self prepare]) return @"";
    JSValue *styles = [_rules invokeMethod:@"styles" withArguments:@[ url ]];
    return styles.isString ? styles.toString : @"";
  }
}
@end
