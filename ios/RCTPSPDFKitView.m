//
//  Copyright © 2018-2026 PSPDFKit GmbH. All rights reserved.
//
//  THIS SOURCE CODE AND ANY ACCOMPANYING DOCUMENTATION ARE PROTECTED BY INTERNATIONAL COPYRIGHT LAW
//  AND MAY NOT BE RESOLD OR REDISTRIBUTED. USAGE IS BOUND TO THE PSPDFKIT LICENSE AGREEMENT.
//  UNAUTHORIZED REPRODUCTION OR DISTRIBUTION IS SUBJECT TO CIVIL AND CRIMINAL PENALTIES.
//  This notice may not be removed from this file.
//

#import "RCTPSPDFKitView.h"
#import <React/RCTUtils.h>
#import "RCTConvert+PSPDFAnnotation.h"
#import "RCTConvert+PSPDFViewMode.h"
#import "RCTConvert+UIBarButtonItem.h"
#import "RCTConvert+PSPDFDocument.h"
#import "RCTConvert+PSPDFConfiguration.h"
#import "RCTNoteAnnotationEditorDismissHandler.h"
#if __has_include("PSPDFKitReactNativeiOS-Swift.h")
#import "PSPDFKitReactNativeiOS-Swift.h"
#else
#import <PSPDFKitReactNativeiOS/PSPDFKitReactNativeiOS-Swift.h>
#endif

#define VALIDATE_DOCUMENT(document, ...) { if (!document.isValid) { NSLog(@"Document is invalid."); NSString *errorCode = (document.isEncrypted) ? @"ENCRYPTED" : @"CORRUPTED"; NSString *errorMessage = (document.isEncrypted) ? @"Could not open document. Document is encrypted." : @"Could not open document: Invalid format or corrupted."; [NutrientNotificationCenter.shared documentLoadFailedWithCode:errorCode message:errorMessage componentID:self.componentID]; if (self.onDocumentLoadFailed) { self.onDocumentLoadFailed(@{ @"error": errorMessage }); } if ([self.delegate respondsToSelector:@selector(pspdfView:didFailToLoadDocumentWithError:)]) { BOOL shouldCallDelegate = YES; if ([self.delegate respondsToSelector:@selector(isEventEmitterReady)]) { shouldCallDelegate = [(id<RCTPSPDFKitViewDelegate>)self.delegate isEventEmitterReady]; } if (shouldCallDelegate) { [self.delegate pspdfView:self didFailToLoadDocumentWithError:errorMessage]; } else { [_sessionStorage addPendingCallback:CallbackTypeOnDocumentLoadFailed]; } } return __VA_ARGS__; }}

@interface RCTPSPDFKitViewController : PSPDFViewController
@property (nonatomic, strong) SessionStorage *sessionStorage;
@end

@interface RCTPSPDFKitView ()<PSPDFDocumentDelegate, PSPDFViewControllerDelegate, PSPDFFlexibleToolbarContainerDelegate, PDFDocumentManagerDelegate, PSPDFDocumentViewControllerDelegate>

@property (nonatomic, nullable) UIViewController *topController;
@property (nonatomic, strong) SessionStorage *sessionStorage;
@property (nonatomic) BOOL isPropsSet;
@property (nonatomic, strong) UITapGestureRecognizer *tapGestureRecognizer;
@property (nonatomic, strong) NSMutableDictionary<NSString *, PSPDFAction *> *pendingActions;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSNumber *> *pendingActionPageIndices;
@property (nonatomic) BOOL isReplayingAction;
/// Last zoom scale reported by the document view controller. Cached so the viewport event and
/// getViewportState can report a value even outside of a zoom callback. Defaults to 1.0.
@property (nonatomic) CGFloat currentZoomScale;
@property (nonatomic) BOOL noteEditorDismissesOnSave;
@property (nonatomic, strong) NSMutableDictionary<NSString *, UIViewController *> *pendingSignatureControllers;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *pendingSignaturePresentationInfo;
@property (nonatomic) BOOL isReplayingSignaturePad;
@property (nonatomic, copy, nullable) NSString *lastTappedSignatureFieldName;
/// Whether the one-time setup in documentDidFinishRendering: has already run for this view.
@property (nonatomic) BOOL hasFinishedInitialRendering;
/// The document whose load has already been reported, so that each document this view shows
/// reports exactly once. Weak: this is only ever compared, never dereferenced after the fact, and
/// it must not keep a replaced document alive. A replaced document going away only nils this out,
/// which reads as "not the current one" and is the right answer. See reportDocumentLoadedIfNeeded.
@property (nonatomic, weak, nullable) PSPDFDocument *lastReportedLoadedDocument;
/// Whether any document load has been reported yet. Separate from lastReportedLoadedDocument
/// because that one is weak, so it cannot tell a first load from a swap whose predecessor has
/// already been deallocated. See reportDocumentLoadedIfNeeded.
@property (nonatomic) BOOL hasReportedDocumentLoad;

@end

@implementation RCTPSPDFKitView

- (instancetype)initWithFrame:(CGRect)frame {
  if ((self = [super initWithFrame:frame])) {
    _pdfController = [[RCTPSPDFKitViewController alloc] init];
    _pdfController.delegate = self;
    _pdfController.annotationToolbarController.delegate = self;
    _sessionStorage = [SessionStorage new];
    ((RCTPSPDFKitViewController *)_pdfController).sessionStorage = _sessionStorage;
    
    // Store the closeButton's target and selector in order to call it later.
      [_sessionStorage setCloseButtonAttributes:@{@"target" : _pdfController.closeButtonItem.target,
                                                  @"action" : NSStringFromSelector(_pdfController.closeButtonItem.action)}];
      
    [_pdfController.closeButtonItem setTarget:self];
    [_pdfController.closeButtonItem setAction:@selector(closeButtonPressed:)];
    _closeButton = _pdfController.closeButtonItem;
    
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(annotationChangedNotification:) name:PSPDFAnnotationChangedNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(annotationChangedNotification:) name:PSPDFAnnotationsAddedNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(annotationChangedNotification:) name:PSPDFAnnotationsRemovedNotification object:nil];

    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(spreadIndexDidChange:) name:PSPDFDocumentViewControllerSpreadIndexDidChangeNotification object:nil];
      
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(documentDidFinishRendering:) name:PSPDFDocumentViewControllerDidConfigureSpreadViewNotification object:nil];

    [[NSNotificationCenter defaultCenter] addObserver:self
                                             selector:@selector(bookmarksDidChange:)
                                                 name:PSPDFBookmarksChangedNotification
                                               object:nil];
      
    _pendingActions = [NSMutableDictionary new];
    _pendingActionPageIndices = [NSMutableDictionary new];
    _currentZoomScale = 1.0;
  }
    
  return self;
}

- (void)setDocument:(PSPDFDocument *)document {
    self.pdfController.document = document;
}

- (void)removeFromSuperview {
  // When the React Native `PSPDFKitView` in unmounted, we need to dismiss the `PSPDFViewController` to avoid orphan popovers.
  // See https://github.com/PSPDFKit/react-native/issues/277
  [self.pdfController dismissViewControllerAnimated:NO completion:NULL];
  [super removeFromSuperview];
}

- (void)dealloc {
  [self destroyViewControllerRelationship];
  [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)didMoveToWindow {
  UIViewController *controller = self.pspdf_parentViewController;
  if (controller == nil || self.window == nil || self.topController != nil) {
    return;
  }
  
  if (self.pdfController.configuration.useParentNavigationBar || self.hideNavigationBar) {
    self.topController = self.pdfController;
  } else {
    self.topController = [[PSPDFNavigationController alloc] initWithRootViewController:self.pdfController];
  }
  
  UIView *topControllerView = self.topController.view;
  topControllerView.translatesAutoresizingMaskIntoConstraints = NO;
  
  [self addSubview:topControllerView];
  [controller addChildViewController:self.topController];
  [self.topController didMoveToParentViewController:controller];
  
  [NSLayoutConstraint activateConstraints:
   @[[topControllerView.topAnchor constraintEqualToAnchor:self.topAnchor],
     [topControllerView.bottomAnchor constraintEqualToAnchor:self.bottomAnchor],
     [topControllerView.leadingAnchor constraintEqualToAnchor:self.leadingAnchor],
     [topControllerView.trailingAnchor constraintEqualToAnchor:self.trailingAnchor],
   ]];

#if !RCT_NEW_ARCH_ENABLED
  // In Old Architecture, mirror reactTag to componentID so NotificationCenter can route events
  self.componentID = [self.reactTag integerValue];
#endif

  self.pdfController.pageIndex = self.pageIndex;
}

- (void)destroyViewControllerRelationship {
  if (self.topController.parentViewController) {
    [self.topController willMoveToParentViewController:nil];
    [self.topController removeFromParentViewController];
  }
    self.pdfController.document = nil;
}

- (void)closeButtonPressed:(nullable id)sender {
  if (self.onCloseButtonPressed) {
    self.onCloseButtonPressed(@{});
  } else {
      // Invoke the closeButtonItem's default behaviour
      id target = [_sessionStorage getCloseButtonAttributes][@"target"];
      NSString *action = [_sessionStorage getCloseButtonAttributes][@"action"];
      
      if (target != nil && action != nil) {
          SEL selector = NSSelectorFromString(action);
          IMP imp = [target methodForSelector:selector];
          void (*func)(id, SEL) = (void *)imp;
          func(target, selector);
      }
  }
  if ([self.delegate respondsToSelector:@selector(pspdfViewDidPressCloseButton:)]) {
    [self.delegate pspdfViewDidPressCloseButton:self];
  }
}

- (UIViewController *)pspdf_parentViewController {
  UIResponder *parentResponder = self;
  while ((parentResponder = parentResponder.nextResponder)) {
    if ([parentResponder isKindOfClass:UIViewController.class]) {
      return (UIViewController *)parentResponder;
    }
  }
  return nil;
}

- (BOOL)enterAnnotationCreationMode:(PSPDFAnnotationString)annotationType withVariant:(PSPDFAnnotationVariantString)annotationVariant {
  [self.pdfController setViewMode:PSPDFViewModeDocument animated:YES];
  [self.pdfController.annotationToolbarController updateHostView:self container:nil viewController:self.pdfController];
    if (annotationType != nil) {
        [self.pdfController.annotationStateManager setState:annotationType];
        [self.pdfController.annotationStateManager setVariant:annotationVariant];
    }
    
    // If already in editing mode, just change the tool
    if ([self.pdfController.annotationToolbarController isToolbarVisible]) {
        return YES;
    } else {
        return [self.pdfController.annotationToolbarController showToolbarAnimated:YES completion:NULL];
    }
}

- (void)deselectAnnotationsOnVisiblePages {
  for (PSPDFPageView *pageView in self.pdfController.visiblePageViews) {
    NSArray<PSPDFAnnotation *> *deselected = pageView.selectedAnnotations;
    // Skipping pages with nothing selected keeps their text selection, which clearing would discard.
    if (deselected.count == 0) {
      continue;
    }
    pageView.selectedAnnotations = @[];
    // The setter does not call the delegate, so report the deselection to JS as Android does.
    // Form elements go separately, the notification center reads the first one as a form field.
    NSPredicate *isFormElement = [NSPredicate predicateWithBlock:^BOOL(id annotation, NSDictionary *bindings) {
      return [annotation isKindOfClass:PSPDFFormElement.class];
    }];
    NSArray<PSPDFAnnotation *> *formElements = [deselected filteredArrayUsingPredicate:isFormElement];
    NSArray<PSPDFAnnotation *> *otherAnnotations = [deselected filteredArrayUsingPredicate:[NSCompoundPredicate notPredicateWithSubpredicate:isFormElement]];
    for (NSArray<PSPDFAnnotation *> *group in @[formElements, otherAnnotations]) {
      if (group.count > 0) {
        [self pdfViewController:self.pdfController didDeselectAnnotations:group onPageView:pageView];
      }
    }
  }
}

- (BOOL)exitCurrentlyActiveMode {
  // Deselecting ends form editing like the form Done button, closing the keyboard and the date or choice popover.
  [self deselectAnnotationsOnVisiblePages];
  if ([self.pdfController.annotationToolbarController isToolbarVisible]) {
    return [self.pdfController.annotationToolbarController hideToolbarAnimated:YES completion:NULL];
  }
  return YES;
}

- (void)enterContentEditingMode {
  [self.pdfController setViewMode:PSPDFViewModeContentEditing animated:YES];
}

- (BOOL)clearSelectedAnnotations {
    if (self.pdfController.visiblePageViews.count == 0) {
        return NO;
    }
    [self deselectAnnotationsOnVisiblePages];
    return YES;
}

- (BOOL)selectAnnotations:(NSArray<NSDictionary *> *)annotationsJSON showContextualMenu:(BOOL)showContextualMenu {
    if (self.pdfController.visiblePageViews.count >= 1 && annotationsJSON.count > 0) {
        PSPDFDocument *document = self.pdfController.document;
        VALIDATE_DOCUMENT(document, NO)
        
        NSMutableArray *annotationsToSelect = [NSMutableArray new];
        NSArray<PSPDFAnnotation *> *allAnnotations = [[document allAnnotationsOfType:PSPDFAnnotationTypeAll].allValues valueForKeyPath:@"@unionOfArrays.self"];
        for (PSPDFAnnotation *annotation in allAnnotations) {
            for (NSDictionary *annotationJSON in annotationsJSON) {
                // Try to find the annotation according to either uuid or name
                if ((![annotationJSON[@"uuid"] isEqual:[NSNull null]] &&
                     ![annotation.uuid isEqual:[NSNull null]] &&
                     [annotation.uuid isEqualToString:annotationJSON[@"uuid"]]) ||
                    (![annotationJSON[@"name"] isEqual:[NSNull null]] &&
                     ![annotation.name isEqual:[NSNull null]] &&
                     [annotation.name isEqualToString:annotationJSON[@"name"]])) {
                          [annotationsToSelect addObject:annotation];
                          break;
                     }
              }
        }
        
        PSPDFPageView * pageView = self.pdfController.visiblePageViews[0];
        [pageView selectAnnotations:annotationsToSelect presentMenu:showContextualMenu animated:YES];
        return YES;
    } else {
        return NO;
    }
}

- (BOOL)saveCurrentDocumentWithError:(NSError *_Nullable *)error {
  return [self.pdfController.document saveWithOptions:nil error:error];
}

// MARK: - PSPDFDocumentDelegate

- (void)pdfDocumentDidSave:(nonnull PSPDFDocument *)document {
  if (self.onDocumentSaved) {
    self.onDocumentSaved(@{});
  }
  if ([self.delegate respondsToSelector:@selector(pspdfViewDidSaveDocument:)]) {
    [self.delegate pspdfViewDidSaveDocument:self];
  }
}

- (void)pdfDocument:(PSPDFDocument *)document saveDidFailWithError:(NSError *)error {
  if (self.onDocumentSaveFailed) {
    self.onDocumentSaveFailed(@{ @"error": error.description });
  }
  if ([self.delegate respondsToSelector:@selector(pspdfView:didFailToSaveDocumentWithError:)]) {
    [self.delegate pspdfView:self didFailToSaveDocumentWithError:error.description];
  }
}

// MARK: - PSPDFViewControllerDelegate (signature pad interception)

// Returns YES when the controller (or the top controller of a wrapping navigation
// controller) is one of the SDK's signature creation/selection UIs.
static BOOL RCTPSPDFControllerIsSignatureUI(UIViewController *controller) {
    UIViewController *target = controller;
    if ([controller isKindOfClass:UINavigationController.class]) {
        target = ((UINavigationController *)controller).topViewController ?: controller;
    }
    for (NSString *className in @[@"PSPDFSignatureCreationViewController",
                                  @"PSPDFSignatureViewController",
                                  @"PSPDFSignatureSelectorViewController"]) {
        Class cls = NSClassFromString(className);
        if (cls != Nil && [target isKindOfClass:cls]) {
            return YES;
        }
    }
    return NO;
}

- (BOOL)pdfViewController:(PSPDFViewController *)pdfController shouldShowController:(UIViewController *)controller options:(nullable NSDictionary<NSString *, id> *)options animated:(BOOL)animated {
    // When we are re-presenting a controller that JS already approved, do not intercept again.
    if (self.isReplayingSignaturePad) {
        return YES;
    }
    if (!RCTPSPDFControllerIsSignatureUI(controller)) {
        return YES;
    }

    // Only intercept presentations that originate from a signature form-field tap.
    // didTapOnAnnotation: runs before the presentation and records the tapped field;
    // signature UI created from the annotation toolbar has no field and stays on the
    // default path (Android likewise only intercepts form-element taps). Consume the
    // recorded name so one tap maps to at most one intercepted presentation and a
    // later unrelated presentation can't pick up a stale field name.
    NSString *tappedSignatureFieldName = self.lastTappedSignatureFieldName;
    if (tappedSignatureFieldName == nil) {
        return YES;
    }
    self.lastTappedSignatureFieldName = nil;

    // Only intercept when we have a handler *and* a way to deliver the event to JS.
    BOOL canDeliverFabric = NO;
    id<RCTPSPDFKitViewDelegate> delegate = (id<RCTPSPDFKitViewDelegate>)self.delegate;
    if (self.hasShouldShowSignaturePad &&
        delegate != nil &&
        [delegate respondsToSelector:@selector(pspdfView:didRequestShouldShowSignaturePadWithPayload:)]) {
        BOOL emitterReady = YES;
        if ([delegate respondsToSelector:@selector(isEventEmitterReady)]) {
            emitterReady = [delegate isEventEmitterReady];
        }
        canDeliverFabric = emitterReady;
    }
    BOOL canDeliverPaper = (self.onShouldShowSignaturePad != nil);
    if (!canDeliverFabric && !canDeliverPaper) {
        return YES;
    }

    // Remember the suppressed controller and its presentation parameters so JS can replay it.
    NSString *requestId = [NSUUID UUID].UUIDString;
    if (!self.pendingSignatureControllers) {
        self.pendingSignatureControllers = [NSMutableDictionary new];
    }
    if (!self.pendingSignaturePresentationInfo) {
        self.pendingSignaturePresentationInfo = [NSMutableDictionary new];
    }
    // At most one suppressed presentation is actionable at a time; drop unanswered
    // requests so their retained controllers can't accumulate if JS never responds.
    [self.pendingSignatureControllers removeAllObjects];
    [self.pendingSignaturePresentationInfo removeAllObjects];
    self.pendingSignatureControllers[requestId] = controller;
    NSMutableDictionary *presentationInfo = [NSMutableDictionary new];
    if (options != nil) {
        presentationInfo[@"options"] = options;
    }
    presentationInfo[@"animated"] = @(animated);
    self.pendingSignaturePresentationInfo[requestId] = presentationInfo;

    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"requestId"] = requestId;
    payload[@"pageIndex"] = @(pdfController.pageIndex);
    payload[@"fullyQualifiedName"] = tappedSignatureFieldName;

    if (canDeliverFabric) {
        [delegate pspdfView:self didRequestShouldShowSignaturePadWithPayload:payload];
    } else {
        self.onShouldShowSignaturePad(payload);
    }

    // Suppress the presentation; JS will decide via showSignaturePad.
    return NO;
}

- (BOOL)showPendingSignaturePadWithRequestId:(NSString *)requestId allow:(BOOL)allow {
    if (!requestId.length) {
        return NO;
    }

    UIViewController *controller = self.pendingSignatureControllers[requestId];
    NSDictionary *presentationInfo = self.pendingSignaturePresentationInfo[requestId];
    if (controller == nil) {
        return NO;
    }

    [self.pendingSignatureControllers removeObjectForKey:requestId];
    [self.pendingSignaturePresentationInfo removeObjectForKey:requestId];

    if (!allow) {
        return YES;
    }

    NSDictionary *options = presentationInfo[@"options"];
    BOOL animated = presentationInfo[@"animated"] == nil ? YES : [presentationInfo[@"animated"] boolValue];

    // Re-present through the SDK's presentation pipeline, but temporarily disable
    // interception so we don't re-enter shouldShowController:.
    self.isReplayingSignaturePad = YES;
    @try {
        [self.pdfController presentViewController:controller options:options animated:animated sender:nil completion:NULL];
    } @finally {
        self.isReplayingSignaturePad = NO;
    }

    return YES;
}

- (BOOL)dismissSignaturePad {
    PSPDFViewController *pdfController = self.pdfController;
    for (NSString *className in @[@"PSPDFSignatureCreationViewController",
                                  @"PSPDFSignatureViewController",
                                  @"PSPDFSignatureSelectorViewController"]) {
        Class cls = NSClassFromString(className);
        if (cls != Nil && [pdfController dismissViewControllerOfClass:cls animated:YES completion:NULL]) {
            return YES;
        }
    }
    // Fallback: the signature UI may be wrapped in a container the class check misses.
    UIViewController *presented = pdfController.presentedViewController;
    if (presented != nil && RCTPSPDFControllerIsSignatureUI(presented)) {
        [presented.presentingViewController dismissViewControllerAnimated:YES completion:NULL];
        return YES;
    }
    return NO;
}

// MARK: - PSPDFViewControllerDelegate (action interception)

- (BOOL)pdfViewController:(PSPDFViewController *)pdfController shouldExecuteAction:(PSPDFAction *)action {
    // When we are replaying an action that JS already approved, do not intercept again.
    if (self.isReplayingAction) {
        return YES;
    }
    // Align with Android: only intercept \"link-like\" actions that can be attached to LinkAnnotation
    // (URL, GoTo, JavaScript, Named, Hide, SubmitForm, ResetForm, RemoteGoTo).
    BOOL isLinkLikeAction =
        [action isKindOfClass:PSPDFURLAction.class] ||
        [action isKindOfClass:PSPDFGoToAction.class] ||
        [action isKindOfClass:PSPDFRemoteGoToAction.class] ||
        [action isKindOfClass:PSPDFJavaScriptAction.class] ||
        [action isKindOfClass:PSPDFNamedAction.class] ||
        [action isKindOfClass:PSPDFHideAction.class] ||
        [action isKindOfClass:PSPDFSubmitFormAction.class] ||
        [action isKindOfClass:PSPDFResetFormAction.class];

    if (!isLinkLikeAction) {
        // For all other actions, let PSPDFKit use its default behavior.
        return YES;
    }
    // Only intercept when we have a handler *and* a way to deliver the event to JS.
    // Otherwise allow default (e.g. open link). This avoids blocking when props haven't
    // been applied yet or when the delegate isn't ready (Fabric).
    BOOL canDeliverFabric = NO;
    id<RCTPSPDFKitViewDelegate> delegate = (id<RCTPSPDFKitViewDelegate>)self.delegate;
    if (self.hasShouldExecuteAction &&
        delegate != nil &&
        [delegate respondsToSelector:@selector(pspdfView:didRequestShouldExecuteActionWithPayload:)]) {
        BOOL emitterReady = YES;
        if ([delegate respondsToSelector:@selector(isEventEmitterReady)]) {
            emitterReady = [delegate isEventEmitterReady];
        }
        canDeliverFabric = emitterReady;
    }
    BOOL canDeliverPaper = (self.onShouldExecuteAction != nil);
    if (!canDeliverFabric && !canDeliverPaper) {
        return YES;
    }
    
    // Generate a stable request identifier and remember the action.
    NSString *requestId = [NSUUID UUID].UUIDString;
    if (!self.pendingActions) {
        self.pendingActions = [NSMutableDictionary new];
    }
    if (!self.pendingActionPageIndices) {
        self.pendingActionPageIndices = [NSMutableDictionary new];
    }
    self.pendingActions[requestId] = action;
    PSPDFPageIndex pageIndex = pdfController.pageIndex;
    self.pendingActionPageIndices[requestId] = @(pageIndex);
    
    // Build payload for JS.
    NSMutableDictionary *payload = [NSMutableDictionary dictionary];
    payload[@"requestId"] = requestId;
    payload[@"pageIndex"] = @(pageIndex);
    
    // Provide a simple action type string.
    NSString *actionType = NSStringFromClass([action class]);
    if (actionType) {
        payload[@"actionType"] = actionType;
    }
    
    // If this is a URL action, include the URL string for convenience.
    if ([action isKindOfClass:PSPDFURLAction.class]) {
        PSPDFURLAction *urlAction = (PSPDFURLAction *)action;
        if (urlAction.URL.absoluteString) {
            payload[@"url"] = urlAction.URL.absoluteString;
        }
    }
    
    // Fabric path: forward via delegate so the Fabric component can emit a codegen event.
    if (canDeliverFabric) {
        id<RCTPSPDFKitViewDelegate> delegate = (id<RCTPSPDFKitViewDelegate>)self.delegate;
        [delegate pspdfView:self didRequestShouldExecuteActionWithPayload:payload];
    } else if (canDeliverPaper) {
        // Legacy path: emit directly via bubbling event.
        self.onShouldExecuteAction(payload);
    }
    
    // Always prevent the default handling; JS will decide via executeAction.
    return NO;
}

// Execute or cancel a previously intercepted action.
- (BOOL)executePendingActionWithRequestId:(NSString *)requestId allow:(BOOL)allow {
    if (!requestId.length) {
        return NO;
    }
    
    PSPDFAction *action = self.pendingActions[requestId];
    NSNumber *pageIndexNumber = self.pendingActionPageIndices[requestId];
    
    if (action == nil) {
        return NO;
    }
    
    // Clear stored state first.
    [self.pendingActions removeObjectForKey:requestId];
    [self.pendingActionPageIndices removeObjectForKey:requestId];
    
    // If the caller decided to cancel, just drop the action.
    if (!allow) {
        return YES;
    }
    
    PSPDFPageIndex pageIndex = self.pdfController.pageIndex;
    if (pageIndexNumber != nil) {
        pageIndex = (PSPDFPageIndex)pageIndexNumber.unsignedIntegerValue;
    }
    
    // Execute the original action using the current controller, but temporarily
    // disable interception so we don't re-enter onShouldExecuteAction.
    self.isReplayingAction = YES;
    @try {
        [self.pdfController executePDFAction:action
                                   targetRect:CGRectZero
                                    pageIndex:pageIndex
                                     animated:YES
                              actionContainer:nil];
    } @finally {
        self.isReplayingAction = NO;
    }
    
    return YES;
}

// MARK: - PSPDFViewControllerDelegate

- (void)pdfViewController:(PSPDFViewController *)pdfController didShowController:(UIViewController *)controller options:(NSDictionary<NSString *, id> *)options animated:(BOOL)animated {
    if (self.noteEditorDismissesOnSave && [controller isKindOfClass:PSPDFNoteAnnotationViewController.class]) {
        [RCTNoteAnnotationEditorDismissHandler installOnNoteController:(PSPDFNoteAnnotationViewController *)controller];
    }
}

- (BOOL)pdfViewController:(PSPDFViewController *)pdfController didTapOnAnnotation:(PSPDFAnnotation *)annotation annotationPoint:(CGPoint)annotationPoint annotationView:(UIView<PSPDFAnnotationPresenting> *)annotationView pageView:(PSPDFPageView *)pageView viewPoint:(CGPoint)viewPoint {
    [NutrientNotificationCenter.shared didTapAnnotationWithAnnotation:annotation annotationPoint:annotationPoint documentID:pdfController.document.documentIdString componentID:self.componentID];

    // Remember which signature field was tapped so shouldShowController: can attach it
    // to the interception payload (the controller itself doesn't expose the field).
    if ([annotation isKindOfClass:PSPDFSignatureFormElement.class]) {
        self.lastTappedSignatureFieldName = ((PSPDFSignatureFormElement *)annotation).fullyQualifiedFieldName;
    } else {
        self.lastTappedSignatureFieldName = nil;
    }
    
  // Fabric path: forward to delegate so Fabric component can emit a codegen event.
  if ([self.delegate respondsToSelector:@selector(pspdfView:didTapAnnotation:)]) {
      id<RCTPSPDFKitViewDelegate> delegate = (id<RCTPSPDFKitViewDelegate>)self.delegate;
      [delegate pspdfView:self didTapAnnotation:annotation];
  } else if (self.onAnnotationTapped) {
      // Legacy (Paper) path: emit directly via bubbling event with InstantJSON payload.
      NSData *annotationData = [annotation generateInstantJSONWithError:NULL];
      if (annotationData != nil) {
          NSDictionary *annotationDictionary = [NSJSONSerialization JSONObjectWithData:annotationData options:kNilOptions error:NULL];
          NSMutableDictionary *updatedDictionary = [[NSMutableDictionary alloc] initWithDictionary:annotationDictionary];
          [updatedDictionary setObject:annotation.uuid forKey:@"uuid"];
          [RCTConvert addMeasurementInfoFromAnnotation:annotation toDictionary:updatedDictionary];
          self.onAnnotationTapped(updatedDictionary);
      }
  }
  // When onShouldExecuteAction is present under New Architecture (Fabric), return NO so
  // PSPDFKit proceeds to shouldExecuteAction:, where we intercept and delegate to JS.
  // On legacy (Paper) we always let PSPDFKit handle taps normally and simply honor
  // disableDefaultActionForTappedAnnotations.
  BOOL hasActionHandler = NO;
  id<RCTPSPDFKitViewDelegate> delegate = (id<RCTPSPDFKitViewDelegate>)self.delegate;
  if (self.hasShouldExecuteAction &&
      delegate != nil &&
      [delegate respondsToSelector:@selector(pspdfView:didRequestShouldExecuteActionWithPayload:)]) {
      hasActionHandler = YES;
  }
  if (hasActionHandler) {
      return NO;
  }
  return self.disableDefaultActionForTappedAnnotations;
}

- (BOOL)pdfViewController:(PSPDFViewController *)pdfController shouldSaveDocument:(nonnull PSPDFDocument *)document withOptions:(NSDictionary<PSPDFDocumentSaveOption,id> *__autoreleasing  _Nonnull * _Nonnull)options {
  return !self.disableAutomaticSaving;
}

- (void)pdfViewController:(PSPDFViewController *)pdfController didConfigurePageView:(PSPDFPageView *)pageView forPageAtIndex:(NSInteger)pageIndex {
  [self onStateChangedForPDFViewController:pdfController pageView:pageView pageAtIndex:pageIndex];
}

- (void)pdfViewController:(PSPDFViewController *)pdfController willBeginDisplayingPageView:(PSPDFPageView *)pageView forPageAtIndex:(NSInteger)pageIndex {
    BOOL hasPageClickGesture = NO;
    for (UIGestureRecognizer *gesture in pageView.gestureRecognizers) {
        if ([gesture.name isEqualToString:@"reactNativePageClick"]) {
            hasPageClickGesture = YES;
            break;
        }
    }
    if (hasPageClickGesture == NO) {
        UITapGestureRecognizer *tapGestureRecognizer = [[UITapGestureRecognizer alloc] init];
        tapGestureRecognizer.name = @"reactNativePageClick";
        [tapGestureRecognizer addTarget:self action:@selector(tapGestureRecognizerDidChangeState:)];
        [_pdfController.interactions.allInteractions allowSimultaneousRecognitionWithGestureRecognizer:tapGestureRecognizer];
        [pageView addGestureRecognizer:tapGestureRecognizer];
    }
    
  [self onStateChangedForPDFViewController:pdfController pageView:pageView pageAtIndex:pageIndex];
}

- (void)pdfViewController:(PSPDFViewController *)pdfController didChangeDocument:(nullable PSPDFDocument *)document {
    if (!document.isValid) {
        
        // For New Architecture (Fabric), check if event emitter is ready before calling delegate
        BOOL shouldCallDelegate = YES;
        if ([self.delegate respondsToSelector:@selector(isEventEmitterReady)]) {
            shouldCallDelegate = [(id<RCTPSPDFKitViewDelegate>)self.delegate isEventEmitterReady];
        }
        
        if ([self.delegate respondsToSelector:@selector(pspdfViewDidReady:)]) {
            if (shouldCallDelegate) {
                [self.delegate pspdfViewDidReady:self];
            } else {
                [_sessionStorage addPendingCallback:CallbackTypeOnReady];
            }
        }
        
        if ([self.delegate respondsToSelector:@selector(pspdfView:didFailToLoadDocumentWithError:)]) {
            if (shouldCallDelegate) {
                NSString *errorCode = (document && document.isEncrypted) ? @"ENCRYPTED" : @"CORRUPTED";
                NSString *errorMessage = (document && document.isEncrypted) ? @"Could not open document. Document is encrypted." : @"Could not open document: Invalid format or corrupted.";
                [self.delegate pspdfView:self didFailToLoadDocumentWithError:errorMessage];
                [NutrientNotificationCenter.shared documentLoadFailedWithCode:errorCode message:errorMessage componentID:self.componentID];
            } else {
                [_sessionStorage addPendingCallback:CallbackTypeOnDocumentLoadFailed];
            }
        }
        
        if ([self isPropsSet] == YES) {
            if (self.onReady) {
                self.onReady(@{});
            }
            if (self.onDocumentLoadFailed) {
                self.onDocumentLoadFailed(@{});
                NSString *errorCode = (document && document.isEncrypted) ? @"ENCRYPTED" : @"CORRUPTED";
                NSString *errorMessage = (document && document.isEncrypted) ? @"Could not open document. Document is encrypted." : @"Could not open document: Invalid format or corrupted.";
                [NutrientNotificationCenter.shared documentLoadFailedWithCode:errorCode message:errorMessage componentID:self.componentID];
            }
        } else {
            [_sessionStorage addPendingCallback:CallbackTypeOnReady];
            [_sessionStorage addPendingCallback:CallbackTypeOnDocumentLoadFailed];
        }
    }
}

- (UIMenu *)pdfViewController:(PSPDFViewController *)sender menuForAnnotations:(NSArray<PSPDFAnnotation *> *)annotations onPageView:(PSPDFPageView *)pageView appearance:(PSPDFEditMenuAppearance)appearance suggestedMenu:(UIMenu *)suggestedMenu {
    
    NSDictionary *annotationButtons = [_sessionStorage getAnnotationContextualMenuItems];
    
    if (annotationButtons[@"appearance"] == nil ||
        appearance == [RCTConvert PSPDFEditMenuAppearance:annotationButtons[@"appearance"]]) {
        
        BOOL retainSuggested = (annotationButtons[@"retainSuggestedMenuItems"] == nil ||
                                [annotationButtons[@"retainSuggestedMenuItems"] boolValue] == YES);
        NSArray *customItems = annotationButtons[@"buttons"] ?: @[];
        NSArray<NSString *> *stockActions = annotationButtons[@"stockActions"] ?: @[];
        BOOL hasCustomItems = (customItems.count > 0);
        BOOL hasStockActions = (stockActions.count > 0);

        // Nothing to customize.
        if (!hasCustomItems && !hasStockActions) {
            return suggestedMenu;
        }

        if (retainSuggested) {
            // Keep all default suggested items and only append/prepend custom items.
            if (!hasCustomItems) {
                return suggestedMenu;
            }
            if (annotationButtons[@"position"] != nil && [annotationButtons[@"position"] isEqualToString:@"start"]) {
                UIMenu *newMenu = [suggestedMenu menuByReplacingChildren:[customItems arrayByAddingObjectsFromArray:suggestedMenu.children]];
                return newMenu;
            } else {
                UIMenu *newMenu = [suggestedMenu menuByReplacingChildren:[suggestedMenu.children arrayByAddingObjectsFromArray:customItems]];
                return newMenu;
            }
        } else {
            // When retainSuggested == false, stockActions are applied by filtering the suggested menu tree.
            // Custom items in `buttons[]` are always added.
            UIMenu *baseMenu = suggestedMenu;
            if (hasStockActions) {
                NSSet<NSString *> *allowed = [NSSet setWithArray:stockActions];
                baseMenu = [self pspdf_filteredMenuFromMenu:suggestedMenu allowedKeys:allowed];
            }

            NSArray *baseChildren = baseMenu.children ?: @[];
            NSArray *finalChildren;
            if (annotationButtons[@"position"] != nil && [annotationButtons[@"position"] isEqualToString:@"start"]) {
                finalChildren = [customItems arrayByAddingObjectsFromArray:baseChildren];
            } else {
                finalChildren = [baseChildren arrayByAddingObjectsFromArray:customItems];
            }

            UIMenu *newMenu = [suggestedMenu menuByReplacingChildren:finalChildren];
            return newMenu;
        }
    } else {
        return suggestedMenu;
    }
}

- (UIMenu *)pdfViewController:(PSPDFViewController *)sender menuForText:(PSPDFGlyphSequence *)glyphs onPageView:(PSPDFPageView *)pageView appearance:(PSPDFEditMenuAppearance)appearance suggestedMenu:(UIMenu *)suggestedMenu {
    
    NSDictionary *textButtons = [_sessionStorage getTextSelectionContextualMenuItems];
    NSArray<NSString *> *stockActions = textButtons[@"stockActions"];
    
    if (textButtons[@"appearance"] == nil ||
        appearance == [RCTConvert PSPDFEditMenuAppearance:textButtons[@"appearance"]]) {
        
        NSArray *customItems = textButtons[@"buttons"];
        if ([textButtons count] == 0 || !customItems) {
            return suggestedMenu;
        }
        
        BOOL retainSuggested = (textButtons[@"retainSuggestedMenuItems"] == nil ||
                                [textButtons[@"retainSuggestedMenuItems"] boolValue] == YES);
        BOOL hasStockActions = (stockActions && [stockActions isKindOfClass:[NSArray class]] && stockActions.count > 0);
        
        // Start from the full suggested menu by default.
        UIMenu *baseMenu = suggestedMenu;
        
        // When retainSuggested is false and explicit stockActions are provided, filter the
        // suggested menu down to only those stock actions. This mirrors the Android behavior
        // where stock strings only matter when retainSuggestedMenuItems is false.
        if (!retainSuggested && hasStockActions) {
            NSSet<NSString *> *allowed = [NSSet setWithArray:stockActions];
            baseMenu = [self pspdf_filteredMenuFromMenu:suggestedMenu allowedKeys:allowed];
        }
        
        NSArray *children;
        if (retainSuggested || hasStockActions) {
            // Either keeping all suggested items (retainSuggested == YES) or using the
            // filtered stock-only menu (retainSuggested == NO && hasStockActions).
            if (textButtons[@"position"] != nil && [textButtons[@"position"] isEqualToString:@"start"]) {
                children = [customItems arrayByAddingObjectsFromArray:baseMenu.children];
            } else {
                children = [baseMenu.children arrayByAddingObjectsFromArray:customItems];
            }
        } else {
            // retainSuggested == NO and no stockActions provided: only show custom items.
            children = customItems;
        }
        
        UIMenu *newMenu = [baseMenu menuByReplacingChildren:children];
        return newMenu;
    } else {
        return suggestedMenu;
    }
}

// Helper to filter a UIMenu so that only actions whose identifier contains one of
// the allowed string keys (case-insensitive) are kept. Submenus are processed
// recursively.
- (UIMenu *)pspdf_filteredMenuFromMenu:(UIMenu *)menu allowedKeys:(NSSet<NSString *> *)allowedKeys {
    NSMutableArray<UIMenuElement *> *filteredChildren = [NSMutableArray array];
    for (UIMenuElement *element in menu.children) {
        if ([element isKindOfClass:UIAction.class]) {
            UIAction *action = (UIAction *)element;
            NSString *rawIdentifier = action.identifier;
            if (rawIdentifier != nil && allowedKeys.count > 0) {
                NSString *identifierLowercased = [rawIdentifier lowercaseString];
                BOOL isAllowed = NO;
                for (NSString *allowedKey in allowedKeys) {
                    if (![allowedKey isKindOfClass:NSString.class]) {
                        continue;
                    }
                    NSString *keyLowercased = [allowedKey lowercaseString];
                    if (keyLowercased.length > 0 && [identifierLowercased containsString:keyLowercased]) {
                        isAllowed = YES;
                        break;
                    }
                }
                if (isAllowed) {
                    [filteredChildren addObject:action];
                }
            }
        } else if ([element isKindOfClass:UIMenu.class]) {
            UIMenu *filteredSubmenu = [self pspdf_filteredMenuFromMenu:(UIMenu *)element allowedKeys:allowedKeys];
            if (filteredSubmenu.children.count > 0) {
                [filteredChildren addObject:filteredSubmenu];
            }
        } else if (allowedKeys.count == 0) {
            // Only keep non-action elements (e.g. separators) when no allow-list is active.
            // When the caller passes stockActions (retainSuggestedMenuItems: false), iOS 26 injects
            // system text services such as Look Up, Translate and Writing Tools as
            // UIDeferredMenuElement/UICommand instances rather than plain UIActions. Passing those
            // through defeated the filter and pushed the custom menu item into the "more" overflow,
            // so drop anything not explicitly allowed.
            [filteredChildren addObject:element];
        }
    }
    return [menu menuByReplacingChildren:filteredChildren];
}

- (void)pdfViewController:(PSPDFViewController *)pdfController didSelectAnnotations:(NSArray<PSPDFAnnotation *> *)annotations onPageView:(PSPDFPageView *)pageView {
    [NutrientNotificationCenter.shared didSelectAnnotationsWithAnnotations:annotations documentID:pdfController.document.documentIdString componentID:self.componentID];
}

- (void)pdfViewController:(PSPDFViewController *)pdfController didDeselectAnnotations:(NSArray<PSPDFAnnotation *> *)annotations onPageView:(PSPDFPageView *)pageView {
    [NutrientNotificationCenter.shared didDeselectAnnotationsWithAnnotations:annotations documentID:pdfController.document.documentIdString componentID:self.componentID];
}

- (void)pdfViewController:(PSPDFViewController *)pdfController didSelectText:(NSString *)text withGlyphs:(NSArray<PSPDFGlyph *> *)glyphs atRect:(CGRect)rect onPageView:(PSPDFPageView *)pageView {
    [NutrientNotificationCenter.shared didSelectTextWithText:text rect:rect documentID:pdfController.document.documentIdString componentID:self.componentID];
}

- (NSArray<PSPDFAnnotation *> *)pdfViewController:(PSPDFViewController *)pdfController shouldSelectAnnotations:(NSArray<PSPDFAnnotation *> *)annotations onPageView:(PSPDFPageView *)pageView {
    
    NSArray *excludedAnnotations = [_sessionStorage getExcludedAnnotations];
    
    if (excludedAnnotations.count == 0) {
        return annotations;
    }
    
    NSPredicate *predicate = [NSPredicate predicateWithBlock:^BOOL(PSPDFAnnotation *annotation, NSDictionary *bindings) {
        for (NSString *excludedUUID in excludedAnnotations) {
            if ([annotation.uuid isEqualToString:excludedUUID] ||
                (annotation.name && [annotation.name isEqualToString:excludedUUID])) {
                return NO; // Exclude this annotation
            }
        }
        return YES; // Include this annotation
    }];
    
    return [annotations filteredArrayUsingPredicate:predicate];
}

// MARK: - PSPDFDocumentViewControllerDelegate

- (void)documentViewController:(PSPDFDocumentViewController *)documentViewController didChangeContinuousSpreadIndex:(CGFloat)oldContinuousSpreadIndex {
    [NutrientNotificationCenter.shared documentScrolledWithSpreadIndex:oldContinuousSpreadIndex
                                                       scrollDirection:_pdfController.configuration.scrollDirection
                                                            documentID:_pdfController.document.documentIdString
                                                            componentID:self.componentID];
    [self emitDocumentViewportChanged];
}

- (void)documentViewController:(PSPDFDocumentViewController *)documentViewController didUpdateZoomScale:(CGFloat)zoomScale forSpreadAtIndex:(NSInteger)spreadIndex {
    self.currentZoomScale = zoomScale;
    [self emitDocumentViewportChanged];
}

// MARK: - Viewport / coordinate conversion

/// Returns the page view for the current page, falling back to the first visible page view.
- (nullable PSPDFPageView *)primaryVisiblePageView {
    PSPDFViewController *controller = self.pdfController;
    PSPDFPageView *pageView = [controller pageViewForPageAtIndex:controller.pageIndex];
    if (pageView == nil) {
        pageView = controller.visiblePageViews.firstObject;
    }
    return pageView;
}

/// Computes the spatial values shared by the viewport event and getViewportState.
/// Returns NO (and leaves out-params untouched) when there is no page view to report on at all,
/// or when it is not laid out yet. A page view that is momentarily off screen still reports, with
/// an empty visiblePdfRect.
- (BOOL)computeViewportPageView:(PSPDFPageView *_Nullable *_Nullable)outPageView
                 visiblePdfRect:(CGRect *_Nullable)outVisibleRect
                  contentOffset:(CGPoint *_Nullable)outContentOffset
               pdfToScreenScale:(CGFloat *_Nullable)outPdfToScreenScale
                       pageSize:(CGSize *_Nullable)outPageSize {
    PSPDFPageView *pageView = [self primaryVisiblePageView];
    PSPDFPageInfo *pageInfo = pageView.pageInfo;
    if (pageView == nil || pageInfo == nil) {
        return NO;
    }
    // The page's extent in the coordinate space pdfCoordinateSpace works in: pageInfo.size
    // already accounts for page rotation and the CropBox, so the page always spans (0, 0) to
    // size there regardless of the raw PDF boxes.
    CGSize pageSize = pageInfo.size;
    // Visible region of the page, in PDF points. pdfCoordinateSpace's origin is the PDF's
    // bottom-left, per PSPDFPageView.h. The conversion is a plain affine map of the whole
    // viewport, so on its own it can reach well past the page (negative origin, height larger
    // than the page). Clip it to the page so the field means the visible region of this page,
    // which is what it documents and what Android's page-clipped getVisiblePdfRect returns.
    CGRect viewportInPdfSpace = [self convertRect:self.bounds toCoordinateSpace:pageView.pdfCoordinateSpace];
    CGRect visiblePdfRect = CGRectIntersection(viewportInPdfSpace, CGRectMake(0.0, 0.0, pageSize.width, pageSize.height));
    if (CGRectIsNull(visiblePdfRect) || CGRectIsEmpty(visiblePdfRect)) {
        // None of the page is on screen, or the view has no size yet. CGRectIntersection hands
        // back CGRectNull for a miss, whose origin is infinite, so normalize to zero. Everything
        // else here still describes where the page sits, and primaryVisiblePageView can hold a
        // page that has just left the screen for a frame or two during a fling, so dropping the
        // whole event would stall the overlay exactly when it is moving fastest.
        visiblePdfRect = CGRectZero;
    }
    // Screen-space offset of the page's top-left relative to the viewport, in points.
    // Deliberately NOT pdfCoordinateSpace here: CGPointZero is pageView's own bounds origin
    // (plain UIKit, top-left, y-down — PSPDFPageView doesn't override view geometry), matching
    // Android's equivalent (PdfView.computeViewportData), which maps the PDF-native top-left
    // through the page's y-flipping transform into the same top-left, y-down convention before
    // negating. Both platforms compute the same quantity here.
    CGPoint pageTopLeftInView = [pageView convertPoint:CGPointZero toView:self];
    // Screen points per PDF point, probed through the same coordinate-space conversion the
    // convertPointToScreen family uses, so a position derived from this scale in JS agrees with
    // those methods by construction rather than by assumption.
    CGPoint pdfSpaceOrigin = [self convertPoint:CGPointZero fromCoordinateSpace:pageView.pdfCoordinateSpace];
    CGPoint pdfSpaceUnitX = [self convertPoint:CGPointMake(1.0, 0.0) fromCoordinateSpace:pageView.pdfCoordinateSpace];
    CGFloat pdfToScreenScale = hypot(pdfSpaceUnitX.x - pdfSpaceOrigin.x, pdfSpaceUnitX.y - pdfSpaceOrigin.y);
    // The conversion every other spatial field here is built from, so a scale that is zero,
    // negative or not a number means the page view is not laid out yet and the rest of the
    // payload describes nothing. Report no state rather than plausible-looking geometry: an
    // off-screen page is a real state worth emitting, an unlaid-out one is not, and letting it
    // through would resolve getViewportState truthily, stopping the overlay's retry loop while
    // computeOverlayItemScreenPoint rejects the same scale and keeps every item on the slow
    // path. Matches PdfView.computeViewportData on Android.
    if (!(pdfToScreenScale > 0.0)) {
        return NO;
    }
    if (outPageView) { *outPageView = pageView; }
    if (outVisibleRect) { *outVisibleRect = visiblePdfRect; }
    if (outContentOffset) { *outContentOffset = CGPointMake(-pageTopLeftInView.x, -pageTopLeftInView.y); }
    if (outPdfToScreenScale) { *outPdfToScreenScale = pdfToScreenScale; }
    if (outPageSize) { *outPageSize = pageSize; }
    return YES;
}

- (void)emitDocumentViewportChanged {
    if (!NutrientNotificationCenter.shared.isInUse) {
        return;
    }
    PSPDFPageView *pageView = nil;
    CGRect visiblePdfRect = CGRectZero;
    CGPoint contentOffset = CGPointZero;
    CGFloat pdfToScreenScale = 1.0;
    CGSize pageSize = CGSizeZero;
    if (![self computeViewportPageView:&pageView
                       visiblePdfRect:&visiblePdfRect
                        contentOffset:&contentOffset
                     pdfToScreenScale:&pdfToScreenScale
                             pageSize:&pageSize]) {
        return;
    }
    NSString *documentID = self.pdfController.document.documentIdString ?: @"";
    [NutrientNotificationCenter.shared documentViewportChangedWithPageIndex:pageView.pageIndex
                                                                 zoomScale:self.currentZoomScale
                                                            visiblePdfRect:visiblePdfRect
                                                             contentOffset:contentOffset
                                                              viewportSize:self.bounds.size
                                                          pdfToScreenScale:pdfToScreenScale
                                                                  pageSize:pageSize
                                                                documentID:documentID
                                                               componentID:self.componentID];
}

- (nullable NSDictionary *)getViewportState {
    PSPDFPageView *pageView = nil;
    CGRect visiblePdfRect = CGRectZero;
    CGPoint contentOffset = CGPointZero;
    CGFloat pdfToScreenScale = 1.0;
    CGSize pageSize = CGSizeZero;
    if (![self computeViewportPageView:&pageView
                       visiblePdfRect:&visiblePdfRect
                        contentOffset:&contentOffset
                     pdfToScreenScale:&pdfToScreenScale
                             pageSize:&pageSize]) {
        return nil;
    }
    NSString *documentID = self.pdfController.document.documentIdString ?: @"";
    return @{
        @"event": @"documentViewportChanged",
        @"documentID": documentID,
        @"pageIndex": @(pageView.pageIndex),
        @"zoomScale": @(self.currentZoomScale),
        @"pdfToScreenScale": @(pdfToScreenScale),
        @"visiblePdfRect": @{ @"x": @(CGRectGetMinX(visiblePdfRect)),
                              @"y": @(CGRectGetMinY(visiblePdfRect)),
                              @"width": @(CGRectGetWidth(visiblePdfRect)),
                              @"height": @(CGRectGetHeight(visiblePdfRect)) },
        @"pageSize": @{ @"width": @(pageSize.width), @"height": @(pageSize.height) },
        @"contentOffset": @{ @"x": @(contentOffset.x), @"y": @(contentOffset.y) },
        @"viewportSize": @{ @"width": @(CGRectGetWidth(self.bounds)),
                            @"height": @(CGRectGetHeight(self.bounds)) },
    };
}

- (nullable NSDictionary *)convertPointToScreen:(CGPoint)point onPageAtIndex:(PSPDFPageIndex)pageIndex {
    PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
    if (pageView == nil) {
        return nil;
    }
    CGPoint screenPoint = [self convertPoint:point fromCoordinateSpace:pageView.pdfCoordinateSpace];
    return @{ @"x": @(screenPoint.x), @"y": @(screenPoint.y) };
}

- (nullable NSDictionary *)convertPointToPage:(CGPoint)point onPageAtIndex:(PSPDFPageIndex)pageIndex {
    PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
    if (pageView == nil) {
        return nil;
    }
    CGPoint pdfPoint = [self convertPoint:point toCoordinateSpace:pageView.pdfCoordinateSpace];
    return @{ @"x": @(pdfPoint.x), @"y": @(pdfPoint.y) };
}

- (nullable NSDictionary *)convertRectToScreen:(CGRect)rect onPageAtIndex:(PSPDFPageIndex)pageIndex {
    PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
    if (pageView == nil) {
        return nil;
    }
    CGRect screenRect = [self convertRect:rect fromCoordinateSpace:pageView.pdfCoordinateSpace];
    return @{ @"x": @(CGRectGetMinX(screenRect)), @"y": @(CGRectGetMinY(screenRect)),
              @"width": @(CGRectGetWidth(screenRect)), @"height": @(CGRectGetHeight(screenRect)) };
}

- (nullable NSDictionary *)convertRectToPage:(CGRect)rect onPageAtIndex:(PSPDFPageIndex)pageIndex {
    PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
    if (pageView == nil) {
        return nil;
    }
    CGRect pdfRect = [self convertRect:rect toCoordinateSpace:pageView.pdfCoordinateSpace];
    return @{ @"x": @(CGRectGetMinX(pdfRect)), @"y": @(CGRectGetMinY(pdfRect)),
              @"width": @(CGRectGetWidth(pdfRect)), @"height": @(CGRectGetHeight(pdfRect)) };
}

// MARK: - PSPDFFlexibleToolbarContainerDelegate

- (void)flexibleToolbarContainerDidShow:(PSPDFFlexibleToolbarContainer *)container {
  PSPDFPageIndex pageIndex = self.pdfController.pageIndex;
  PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
  [self onStateChangedForPDFViewController:self.pdfController pageView:pageView pageAtIndex:pageIndex];
}

- (void)flexibleToolbarContainerDidHide:(PSPDFFlexibleToolbarContainer *)container {
  PSPDFPageIndex pageIndex = self.pdfController.pageIndex;
  PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
  [self onStateChangedForPDFViewController:self.pdfController pageView:pageView pageAtIndex:pageIndex];
}

// MARK: - Forms

- (NSDictionary<NSString *, id> *)getFormFieldValue:(NSString *)fullyQualifiedName {
  if (fullyQualifiedName.length == 0) {
    NSLog(@"Invalid fully qualified name.");
    return nil;
  }
  
  PSPDFDocument *document = self.pdfController.document;
  VALIDATE_DOCUMENT(document, nil)
  
  for (PSPDFFormElement *formElement in document.formParser.forms) {
    if ([formElement.fullyQualifiedFieldName isEqualToString:fullyQualifiedName]) {
      id formFieldValue = formElement.value;
      return @{@"value": formFieldValue ?: [NSNull new]};
    }
  }
  
  return @{@"error": @"Failed to get the form field value."};
}

- (BOOL)setFormFieldValue:(NSString *)value fullyQualifiedName:(NSString *)fullyQualifiedName {
  if (fullyQualifiedName.length == 0) {
    NSLog(@"Invalid fully qualified name.");
    return NO;
  }
  
  PSPDFDocument *document = self.pdfController.document;
  VALIDATE_DOCUMENT(document, NO)

  BOOL success = NO;
  for (PSPDFFormElement *formElement in document.formParser.forms) {
    if ([formElement.fullyQualifiedFieldName isEqualToString:fullyQualifiedName]) {
      if ([formElement isKindOfClass:PSPDFButtonFormElement.class]) {
        if ([value isEqualToString:@"selected"]) {
          [(PSPDFButtonFormElement *)formElement select];
          success = YES;
        } else if ([value isEqualToString:@"deselected"]) {
          [(PSPDFButtonFormElement *)formElement deselect];
          success = YES;
        }
      } else if ([formElement isKindOfClass:PSPDFChoiceFormElement.class]) {
        ((PSPDFChoiceFormElement *)formElement).selectedIndices = [NSIndexSet indexSetWithIndex:value.integerValue];
        success = YES;
      } else if ([formElement isKindOfClass:PSPDFTextFieldFormElement.class]) {
        formElement.contents = value;
        success = YES;
      } else if ([formElement isKindOfClass:PSPDFSignatureFormElement.class]) {
        NSLog(@"Signature form elements are not supported.");
        success = NO;
      } else {
        NSLog(@"Unsupported form element.");
        success = NO;
      }
      break;
    }
  }
  return success;
}

// MARK: - Notifications

- (void)annotationChangedNotification:(NSNotification *)notification {
    [NutrientNotificationCenter.shared annotationsChangedWithNotification:notification
                                                               documentID:self.pdfController.document.documentIdString
                                                              componentID:self.componentID];
  id object = notification.object;
  NSArray <PSPDFAnnotation *> *annotations;
  if ([object isKindOfClass:NSArray.class]) {
    annotations = object;
  } else if ([object isKindOfClass:PSPDFAnnotation.class]) {
    annotations = @[object];
  } else {
    if (self.onAnnotationsChanged) {
      self.onAnnotationsChanged(@{@"error" : @"Invalid annotation error."});
    }
    return;
  }
  
  NSString *name = notification.name;
  NSString *change;
  if ([name isEqualToString:PSPDFAnnotationChangedNotification]) {
    change = @"changed";
  } else if ([name isEqualToString:PSPDFAnnotationsAddedNotification]) {
    change = @"added";
  } else if ([name isEqualToString:PSPDFAnnotationsRemovedNotification]) {
    change = @"removed";
  }
  
  NSArray <NSDictionary *> *annotationsJSON = [RCTConvert instantJSONFromAnnotations:annotations error:NULL];
  // Fabric path: delegate with JSON string; Paper path: structured payload
  if ([self.delegate respondsToSelector:@selector(pspdfView:didChangeAnnotationsWithChange:annotationsJSONString:)]) {
    NSError *err = nil;
    NSData *jsonData = [NSJSONSerialization dataWithJSONObject:annotationsJSON options:0 error:&err];
    NSString *jsonString = jsonData ? [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] : @"[]";
    [self.delegate pspdfView:self didChangeAnnotationsWithChange:change annotationsJSONString:jsonString];
  } else if (self.onAnnotationsChanged) {
    self.onAnnotationsChanged(@{ @"change" : change, @"annotations" : annotationsJSON });
  }
}

- (void)bookmarksDidChange:(NSNotification *)notification {
    [NutrientNotificationCenter.shared bookmarksChangedWithNotification:notification
                                                             documentID:self.pdfController.document.documentIdString
                                                            componentID:self.componentID];
}

- (void)tapGestureRecognizerDidChangeState:(UIGestureRecognizer *)gestureRecognizer {
    if (gestureRecognizer.state == UIGestureRecognizerStateEnded) {
        // Calculates the CGPoint location on the specific page
        PSPDFDocumentViewController *documentViewController = self.pdfController.documentViewController;
        PSPDFPageIndex pageIndex = [documentViewController.layout pageRangeForSpreadAtIndex:documentViewController.spreadIndex].location;
        PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
        CGPoint point = [gestureRecognizer locationInView:gestureRecognizer.view];
        
        // Uses visiblePageIndex to determine which page was clicked when pageMode is double (side-by-side on iPad)
        CGPoint visiblePoint = [gestureRecognizer locationInView:pageView];
        PSPDFPageView *visiblePageView = [documentViewController visiblePageViewAtPoint:visiblePoint];
        PSPDFPageIndex visiblePageIndex = visiblePageView.pageIndex;
        
        [NutrientNotificationCenter.shared didTapDocumentWithTapPoint:point
                                                            pageIndex:visiblePageIndex
                                                           documentID:self.pdfController.document.documentIdString
                                                          componentID:self.componentID];
    }
}

- (void)spreadIndexDidChange:(NSNotification *)notification {
    PSPDFDocumentViewController *documentViewController = self.pdfController.documentViewController;
    if (notification.object != documentViewController) { return; }
    PSPDFPageIndex pageIndex = [documentViewController.layout pageRangeForSpreadAtIndex:documentViewController.spreadIndex].location;
    PSPDFPageView *pageView = [self.pdfController pageViewForPageAtIndex:pageIndex];
    [self onStateChangedForPDFViewController:self.pdfController pageView:pageView pageAtIndex:pageIndex];
    [NutrientNotificationCenter.shared documentPageChangedWithPageIndex:pageIndex >= self.pdfController.document.pageCount ? 0 : pageIndex
                                                             documentID:self.pdfController.document.documentIdString
                                                            componentID:self.componentID];
    
}

/// Reports the current document as loaded, unless this view has reported it already.
///
/// The load path has four exits — the delegate and the onDocumentLoaded prop, plus the deferred
/// version of each in processPendingCallbacks: — and each of them used to emit unguarded. That
/// emits once per load today only because the two are mutually exclusive by architecture: the
/// delegate is set from NutrientView.mm and the prop block only ever from the legacy view
/// manager. Nothing states that anywhere, and a subscriber that sees the event twice reacts by
/// dropping its viewport and re-pulling, which for NutrientOverlay means blanking every item in
/// between. Guarding here makes once-per-document a property of this method rather than of the
/// bridge's wiring.
- (void)reportDocumentLoadedIfNeeded {
    PSPDFDocument *document = _pdfController.document;
    if (document == nil || document == self.lastReportedLoadedDocument) {
        return;
    }
    BOOL isReplacement = self.hasReportedDocumentLoad;
    self.lastReportedLoadedDocument = document;
    self.hasReportedDocumentLoad = YES;
    if (isReplacement) {
        // A swapped-in document lays out at its own fit zoom, but didUpdateZoomScale:forSpreadAtIndex:
        // is not called for that, so the cache would keep whatever the previous document was
        // zoomed to. Positions stay right either way because they come from the live-probed
        // pdfToScreenScale, but NutrientOverlay scales every item by this. Reset before
        // reporting, since reporting is what sends JS back for a viewport state.
        // Fit is the right value for the `document` prop, the only way in from React Native. A
        // view state applying its own zoom before the load is reported would need the real one.
        _currentZoomScale = 1.0;
    }
    [NutrientNotificationCenter.shared documentLoadedWithDocumentID:document.documentIdString componentID:self.componentID];
}

- (void)documentDidFinishRendering:(NSNotification *)notification {
    // Posted for every spread view configured anywhere in the process, and this observer is no
    // longer removed after the first one (see below), so without a filter a sibling view's
    // rendering would run all of this against this view's document. PSPDFViewController's own
    // didConfigureSpreadView: filters the same way.
    if (notification.object != _pdfController.documentViewController) {
        return;
    }
    // Re-asserted on every spread view because a document swap can bring a new
    // documentViewController, and the viewport events are driven by its delegate callbacks.
    // Assigning the same delegate again costs nothing.
    _pdfController.documentViewController.delegate = self;

    // The observer used to be torn down here, after the first notification. It now stays for the
    // lifetime of the view, because a document set later through the `document` prop has to
    // report as loaded too, as it does on Android; otherwise nothing tracking document changes
    // hears about a swap, and NutrientOverlay goes on placing items with the previous document's
    // page size. Everything below this guard is initial-view setup and still runs exactly once,
    // so the onDocumentLoaded and onReady prop callbacks keep their existing behaviour and only
    // the NotificationCenter event repeats.
    if (_hasFinishedInitialRendering) {
        [self reportDocumentLoadedIfNeeded];
        return;
    }
    _hasFinishedInitialRendering = YES;

    // For New Architecture (Fabric), check if event emitter is ready before calling delegate
    BOOL shouldCallDelegate = YES;
    if ([self.delegate respondsToSelector:@selector(isEventEmitterReady)]) {
        shouldCallDelegate = [(id<RCTPSPDFKitViewDelegate>)self.delegate isEventEmitterReady];
    }
    
    if ([self.delegate respondsToSelector:@selector(pspdfViewDidDocumentLoad:)]) {
        if (shouldCallDelegate) {
            [self.delegate pspdfViewDidDocumentLoad:self];
            [self reportDocumentLoadedIfNeeded];
        } else {
            [_sessionStorage addPendingCallback:CallbackTypeOnDocumentLoaded];
        }
    }
    
    if ([self.delegate respondsToSelector:@selector(pspdfViewDidReady:)]) {
        if (shouldCallDelegate) {
            [self.delegate pspdfViewDidReady:self];
        } else {
          [_sessionStorage addPendingCallback:CallbackTypeOnReady];
        }
    }
    
    if ([self isPropsSet] == YES) {
        if (self.onReady) {
            self.onReady(@{});
        }
        
        if (self.onDocumentLoaded) {
            self.onDocumentLoaded(@{});
            [self reportDocumentLoadedIfNeeded];
        }
    } else {
        [_sessionStorage addPendingCallback:CallbackTypeOnReady];
        [_sessionStorage addPendingCallback:CallbackTypeOnDocumentLoaded];
    }
}

// MARK: - Customize the Toolbar

- (void)setLeftBarButtonItems:(nullable NSArray *)items forViewMode:(nullable NSString *) viewMode animated:(BOOL)animated {
  NSMutableArray *leftItems = [NSMutableArray array];
  for (id item in items) {
      if ([item isKindOfClass:[NSString class]]) {
          UIBarButtonItem *barButtonItem = [RCTConvert uiBarButtonItemFrom:item forViewController:self.pdfController];
          if (barButtonItem && ![self.pdfController.navigationItem.rightBarButtonItems containsObject:barButtonItem]) {
            [leftItems addObject:barButtonItem];
          }
      } else if ([item isKindOfClass:[NSDictionary class]]) {
          UIImage *image = [[UIImage imageNamed:[item objectForKey:@"image"]]
                            imageWithRenderingMode:([item objectForKey:@"applyTemplate"] == nil || [[item objectForKey:@"applyTemplate"] isEqual:@YES]) ?
                            UIImageRenderingModeAlwaysTemplate : UIImageRenderingModeAlwaysOriginal];
          UIBarButtonItem *barButtonItem = [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:self action:@selector(handleCustomBarButtonEvent:)];
          [_sessionStorage addBarButtonItem:barButtonItem key:[item objectForKey:@"id"]];
          if (barButtonItem && ![self.pdfController.navigationItem.rightBarButtonItems containsObject:barButtonItem]) {
            [leftItems addObject:barButtonItem];
          }
      }
  }
  
  if (viewMode.length) {
    [self.pdfController.navigationItem setLeftBarButtonItems:[leftItems copy] forViewMode:[RCTConvert PSPDFViewMode:viewMode] animated:animated];
  } else {
    [self.pdfController.navigationItem setLeftBarButtonItems:[leftItems copy] animated:animated];
  }
}

- (void)setRightBarButtonItems:(nullable NSArray <NSString *> *)items forViewMode:(nullable NSString *) viewMode animated:(BOOL)animated {
    NSMutableArray *rightItems = [NSMutableArray array];
    for (id item in items) {
        if ([item isKindOfClass:[NSString class]]) {
            UIBarButtonItem *barButtonItem = [RCTConvert uiBarButtonItemFrom:item forViewController:self.pdfController];
            if (barButtonItem && ![self.pdfController.navigationItem.leftBarButtonItems containsObject:barButtonItem]) {
              [rightItems addObject:barButtonItem];
            }
        } else if ([item isKindOfClass:[NSDictionary class]]) {
            UIImage *image = [[UIImage imageNamed:[item objectForKey:@"image"]]
                              imageWithRenderingMode:([item objectForKey:@"applyTemplate"] == nil || [[item objectForKey:@"applyTemplate"] isEqual:@YES]) ?
                              UIImageRenderingModeAlwaysTemplate : UIImageRenderingModeAlwaysOriginal];
            UIBarButtonItem *barButtonItem = [[UIBarButtonItem alloc] initWithImage:image style:UIBarButtonItemStylePlain target:self action:@selector(handleCustomBarButtonEvent:)];
            [_sessionStorage addBarButtonItem:barButtonItem key:[item objectForKey:@"id"]];
            if (barButtonItem && ![self.pdfController.navigationItem.leftBarButtonItems containsObject:barButtonItem]) {
              [rightItems addObject:barButtonItem];
            }
        }
    }
  
  if (viewMode.length) {
    [self.pdfController.navigationItem setRightBarButtonItems:[rightItems copy] forViewMode:[RCTConvert PSPDFViewMode:viewMode] animated:animated];
  } else {
    [self.pdfController.navigationItem setRightBarButtonItems:[rightItems copy] animated:animated];
  }
}

- (NSArray <NSString *> *)getLeftBarButtonItemsForViewMode:(NSString *)viewMode {
  NSArray *items;
  if (viewMode.length) {
    items = [self.pdfController.navigationItem leftBarButtonItemsForViewMode:[RCTConvert PSPDFViewMode:viewMode]];
  } else {
    items = [self.pdfController.navigationItem leftBarButtonItems];
  }
  
  return [self buttonItemsStringFromUIBarButtonItems:items];
}

- (NSArray <NSString *> *)getRightBarButtonItemsForViewMode:(NSString *)viewMode {
  NSArray *items;
  if (viewMode.length) {
    items = [self.pdfController.navigationItem rightBarButtonItemsForViewMode:[RCTConvert PSPDFViewMode:viewMode]];
  } else {
    items = [self.pdfController.navigationItem rightBarButtonItems];
  }
  
  return [self buttonItemsStringFromUIBarButtonItems:items];
}

// MARK: - Customize the Annotation Contextual Menu

- (void)setAnnotationContextualMenuItems:(NSDictionary *)items {
    
    NSArray *buttonItems = items[@"buttons"];
    
    NSMutableArray<UIAction *> *updatedButtons = [NSMutableArray array];
    NSMutableArray<NSString *> *stockActions = [NSMutableArray array];
    for (id rawItem in buttonItems) {
        if ([rawItem isKindOfClass:NSString.class]) {
            // Stock item identifier; keep separately so we can filter the suggestedMenu later.
            [stockActions addObject:(NSString *)rawItem];
            continue;
        }

        if (![rawItem isKindOfClass:NSDictionary.class]) {
            continue;
        }

        NSDictionary *item = (NSDictionary *)rawItem;
        UIAction *menuAction = [UIAction actionWithTitle:item[@"title"] image:nil identifier:item[@"id"] handler:^(__kindof UIAction * _Nonnull action) {
            [self handleCustomAnnotationContextualMenuItemEvent:action];
        }];

        if (item[@"image"]) {
            // First check if the image specified is a system image
            UIImage *image = [UIImage systemImageNamed:item[@"image"]];
            // Otherwise lookup the image from the app bundle
            if (image == nil) {
                image = [[UIImage imageNamed:item[@"image"]]
                         imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
            }
            [menuAction setImage:image];
        }
        [updatedButtons addObject:menuAction];
    }
    
    NSMutableDictionary *updatedItems = [NSMutableDictionary dictionaryWithDictionary:items];
    [updatedItems setObject:updatedButtons forKey:@"buttons"];
    if (stockActions.count > 0) {
        [updatedItems setObject:stockActions forKey:@"stockActions"];
    } else {
        [updatedItems removeObjectForKey:@"stockActions"];
    }
    
    [_sessionStorage setAnnotationContextualMenuItems:updatedItems];
}

// MARK: - Customize the Text Selection Contextual Menu

- (void)setTextSelectionContextualMenuItems:(NSDictionary *)items {
    
    NSArray *buttonItems = items[@"buttons"];
    
    NSMutableArray *customButtons = [NSMutableArray array];
    NSMutableArray<NSString *> *stockActions = [NSMutableArray array];
    for (id rawItem in buttonItems) {
        if ([rawItem isKindOfClass:NSString.class]) {
            // Stock item identifier; keep separately so we can filter the suggestedMenu later.
            [stockActions addObject:(NSString *)rawItem];
        } else if ([rawItem isKindOfClass:NSDictionary.class]) {
            NSDictionary *item = (NSDictionary *)rawItem;
            UIAction *menuAction = [UIAction actionWithTitle:item[@"title"] image:nil identifier:item[@"id"] handler:^(__kindof UIAction * _Nonnull action) {
              [self handleCustomTextSelectionContextualMenuItemEvent:action];
            }];
            
            if (item[@"image"]) {
                // First check if the image specified is a system image
                UIImage *image = [UIImage systemImageNamed:item[@"image"]];
                // Otherwise lookup the image from the app bundle
                if (image == nil) {
                    image = [[UIImage imageNamed:item[@"image"]]
                             imageWithRenderingMode:UIImageRenderingModeAlwaysTemplate];
                }
                [menuAction setImage:image];
            }
            [customButtons addObject:menuAction];
        }
    }
    
    NSMutableDictionary *updatedItems = [NSMutableDictionary dictionaryWithDictionary:items];
    [updatedItems setObject:customButtons forKey:@"buttons"];
    if (stockActions.count > 0) {
        [updatedItems setObject:stockActions forKey:@"stockActions"];
    } else {
        [updatedItems removeObjectForKey:@"stockActions"];
    }
    
    [_sessionStorage setTextSelectionContextualMenuItems:updatedItems];
}

// MARK: - Text Selection Contextual Menu Event Handling

- (void)handleCustomTextSelectionContextualMenuItemEvent:(id)sender {
    UIAction *actionButton = (UIAction *)sender;
    if (self.onCustomTextSelectionContextualMenuItemTapped) {
        NSString *customId = actionButton.identifier;
        if (customId != nil) {
            self.onCustomTextSelectionContextualMenuItemTapped(@{ @"id" : customId });
        }
    }
    NSString *customId = actionButton.identifier;
    if (customId && [self.delegate respondsToSelector:@selector(pspdfView:didTapCustomTextSelectionMenuItemWithId:)]) {
        [self.delegate pspdfView:self didTapCustomTextSelectionMenuItemWithId:customId];
    }
}

// MARK: - Specify Annotations that cannot be selected

- (void)setExcludedAnnotations:(NSArray *)annotations {
    [_sessionStorage setExcludedAnnotations:annotations];
}

- (BOOL)setUserInterfaceVisible:(BOOL)visible {
    [self.pdfController setUserInterfaceVisible:visible animated:YES];
    return YES;
}

// MARK: - Helpers

- (void)didSetProps:(NSArray<NSString *> *)changedProps {
    [super didSetProps:changedProps];
    [self setIsPropsSet:YES];
    [self processPendingCallbacks];
    // Only apply config once all React props have been loaded
    if (_configurationJSON != nil) {
        [self applyDocumentConfiguration:_configurationJSON];
    }
}

- (void)processPendingCallbacks {
    NSArray *pending = [_sessionStorage getPendingCallbacks];
    [self processPendingCallbacks:pending];
}

- (void)processPendingCallbacks:(NSArray *)pending {
    for (int i = 0; i < pending.count; i++) {
        CallbackType callback = [pending[i] integerValue];
        switch (callback) {
            case CallbackTypeOnReady:
                if ([self.delegate respondsToSelector:@selector(pspdfViewDidReady:)]) {
                  [self.delegate pspdfViewDidReady:self];
                }
                if (self.onReady) {
                    self.onReady(@{});
                }
                break;
                
            case CallbackTypeOnDocumentLoaded:
                if ([self.delegate respondsToSelector:@selector(pspdfViewDidDocumentLoad:)]) {
                    [self.delegate pspdfViewDidDocumentLoad:self];
                    [self reportDocumentLoadedIfNeeded];
                }
                if (self.onDocumentLoaded) {
                    self.onDocumentLoaded(@{});
                    [self reportDocumentLoadedIfNeeded];
                }
                break;
                
            case CallbackTypeOnDocumentLoadFailed: {
                NSString *errorCode = (_pdfController.document && _pdfController.document.isEncrypted) ? @"ENCRYPTED" : @"CORRUPTED";
                NSString *errorMessage = (_pdfController.document && _pdfController.document.isEncrypted) ? @"Could not open document. Document is encrypted." : @"Could not open document: Invalid format or corrupted.";
                if ([self.delegate respondsToSelector:@selector(pspdfView:didFailToLoadDocumentWithError:)]) {
                    [self.delegate pspdfView:self didFailToLoadDocumentWithError:errorMessage];
                    [NutrientNotificationCenter.shared documentLoadFailedWithCode:errorCode message:errorMessage componentID:self.componentID];
                }
                if (self.onDocumentLoadFailed) {
                    self.onDocumentLoadFailed(@{});
                    [NutrientNotificationCenter.shared documentLoadFailedWithCode:errorCode message:errorMessage componentID:self.componentID];
                }
                break;
            }
                
            default:
                break;
        }
        [_sessionStorage removePendingCallback:callback];
    }
}

- (void)applyDocumentConfiguration:(id)configuration {
    // Reconfiguring the controller rebuilds page view controllers, so flush any
    // committed-but-unsaved annotations first — see -flushDirtyAnnotationsIfNeeded.
    [self flushDirtyAnnotationsIfNeeded];

    [self.pdfController updateConfigurationWithBuilder:^(PSPDFConfigurationBuilder *builder) {
        [builder setupFromJSON:configuration];
    }];

    // iOS-only opt-in: make the comment editor save-and-dismiss in one step. Applied when the editor
    // is shown, in -pdfViewController:didShowController:options:animated:.
    self.noteEditorDismissesOnSave = [RCTConvert BOOL:configuration[@"iOSNoteEditorDismissesOnSave"]];

    [self postProcessConfigurationOptionsWithJSON:configuration forPDFViewController:self.pdfController];
}

- (void)flushDirtyAnnotationsIfNeeded {
    // A reconfigure (Legacy: applyDocumentConfiguration:) or a document rebuild from disk
    // (New Architecture: NutrientView.mm updateProps) replaces the page view controllers /
    // the document, so a committed-but-unsaved annotation would be silently lost. Flush it
    // first whenever the document is dirty — but only when automatic saving is actually
    // enabled. If the consumer opted out of autosave they manage persistence themselves, and
    // we must not write to disk on their behalf; this mirrors the veto we already apply in
    // -pdfViewController:shouldSaveDocument:. Note that -saveCurrentDocumentWithError: saves the
    // document directly, bypassing that delegate, so the gate has to be re-checked here.
    //
    // Two inputs make up the effective autosave state. `PDFConfiguration.isAutosaveEnabled`
    // carries the supported configuration-object setting (`disableAutomaticSaving` /
    // `autosaveEnabled`), which is honored on both architectures. `self.disableAutomaticSaving`
    // is the deprecated top-level Legacy view prop (a silent no-op on the New Architecture —
    // see https://nutrient.atlassian.net/browse/HYB-1000). Check both so the flush honors
    // whichever path the consumer used. Failures surface through the existing
    // PSPDFDocumentDelegate route (pdfDocument:saveDidFailWithError:), which fires onDocumentSaveFailed.
    BOOL autosaveEnabled = self.pdfController.configuration.isAutosaveEnabled && !self.disableAutomaticSaving;
    if (!autosaveEnabled) {
        return;
    }
    PSPDFDocument *document = self.pdfController.document;
    if (document.isValid && document.hasDirtyAnnotations) {
        [self saveCurrentDocumentWithError:NULL];
    }
}

// These options are configuration options in Android, but not on iOS, so we apply them
// manually after we update the document configuration.
- (void)postProcessConfigurationOptionsWithJSON:(id)json forPDFViewController:(PSPDFViewController *)controller {
  if (json) {
    NSDictionary *dictionary = [RCTConvert processConfigurationOptionsDictionaryForPrefix:[RCTConvert NSDictionary:json]];
    if (dictionary[@"toolbarTitle"]) {
      NSString *title = [RCTConvert NSString:dictionary[@"toolbarTitle"]];
      controller.title = title;
    }
    if (dictionary[@"invertColors"]) {
      BOOL shouldInvertColors = [RCTConvert BOOL:dictionary[@"invertColors"]];
      controller.appearanceModeManager.appearanceMode = shouldInvertColors ? PSPDFAppearanceModeNight : PSPDFAppearanceModeDefault;
    }
      
    if ([dictionary objectForKey:@"documentPassword"]) {
        [controller.document unlockWithPassword:[dictionary objectForKey:@"documentPassword"]];
    }
      
    // Apply any measurementValueConfigurations once the document is loaded
    if ([dictionary objectForKey:@"measurementValueConfigurations"]) {
        NSArray *configs = [dictionary objectForKey:@"measurementValueConfigurations"];
          for (NSDictionary *config in configs) {
              [PspdfkitMeasurementConverter addMeasurementValueConfigurationWithDocument:controller.document
                                                                             configuration:config];
          }
      }
    
    if (dictionary[@"fileConflictResolution"]) {
        [_sessionStorage setFileConflictResolution:dictionary[@"fileConflictResolution"]];
    }
      
    if ([dictionary objectForKey:@"documentInfoOptions"]) {
      NSArray<NSString *> *iOSDocumentInfoOptions = [dictionary objectForKey:@"documentInfoOptions"];
      NSMutableArray<NSString *> *availableControllerOptions = [NSMutableArray array];

      for (NSString *optionString in iOSDocumentInfoOptions) {
          PSPDFDocumentInfoOption option = [RCTConvert PSPDFDocumentInfoOption:optionString];
          [availableControllerOptions addObject:option];
      }
      controller.documentInfoCoordinator.availableControllerOptions = [availableControllerOptions copy];
      }
      
      // Apply toolbar position configuration
      if ([dictionary objectForKey:@"toolbarPosition"] || [dictionary objectForKey:@"supportedToolbarPositions"]) {
          // Helper function to convert position string to enum
          PSPDFFlexibleToolbarPosition (^convertPositionString)(NSString *) = ^PSPDFFlexibleToolbarPosition(NSString *positionString) {
              if ([positionString isEqualToString:@"top"]) {
                  return PSPDFFlexibleToolbarPositionTop;
              } else if ([positionString isEqualToString:@"left"]) {
                  return PSPDFFlexibleToolbarPositionLeft;
              } else if ([positionString isEqualToString:@"right"]) {
                  return PSPDFFlexibleToolbarPositionRight;
              }
              return PSPDFFlexibleToolbarPositionTop;
          };
          
          // Helper function to apply toolbar position configuration
          void (^applyToolbarPosition)(PSPDFFlexibleToolbar *) = ^(PSPDFFlexibleToolbar *toolbar) {
              if (toolbar != nil) {
                  // Set supported toolbar positions
                  if ([dictionary objectForKey:@"supportedToolbarPositions"]) {
                      NSArray<NSString *> *positions = [dictionary objectForKey:@"supportedToolbarPositions"];
                      PSPDFFlexibleToolbarPosition supportedPositions = 0;
                      for (NSString *positionString in positions) {
                          supportedPositions |= convertPositionString(positionString);
                      }
                      toolbar.supportedToolbarPositions = supportedPositions;
                  }
                  
                  // Set toolbar position
                  if ([dictionary objectForKey:@"toolbarPosition"]) {
                      NSString *positionString = [dictionary objectForKey:@"toolbarPosition"];
                      toolbar.toolbarPosition = convertPositionString(positionString);
                  }
              }
          };
          
          if ([PSPDFKitGlobal isFeatureEnabled:PSPDFFeatureMaskAnnotationEditing]) {
              PSPDFAnnotationToolbar *annotationToolbar = controller.annotationToolbarController.annotationToolbar;
              applyToolbarPosition(annotationToolbar);
          }
          
          if ([PSPDFKitGlobal isFeatureEnabled:PSPDFFeatureMaskDocumentEditing] &&
              controller.documentEditorController.toolbarController != nil) {
              PSPDFFlexibleToolbar *documentEditorToolbar = controller.documentEditorController.toolbarController.documentEditorToolbar;
              applyToolbarPosition(documentEditorToolbar);
          }
      }
   }
}

- (void)onStateChangedForPDFViewController:(PSPDFViewController *)pdfController pageView:(PSPDFPageView *)pageView pageAtIndex:(NSInteger)pageIndex {
  
    BOOL isDocumentLoaded = [pdfController.document isValid];
    PSPDFPageCount pageCount = pdfController.document.pageCount;
    BOOL isAnnotationToolBarVisible = [pdfController.annotationToolbarController isToolbarVisible];
    BOOL hasSelectedAnnotations = pageView.selectedAnnotations.count > 0;
    BOOL hasSelectedText = pageView.selectionView.selectedText.length > 0;
    BOOL isFormEditingActive = NO;
    for (PSPDFAnnotation *annotation in pageView.selectedAnnotations) {
      if ([annotation isKindOfClass:PSPDFWidgetAnnotation.class]) {
        isFormEditingActive = YES;
        break;
      }
    }
    NSDictionary *stateDict = @{@"documentLoaded" : @(isDocumentLoaded),
                          @"currentPageIndex" : @(pdfController.pageIndex),
                          @"pageCount" : @(pageCount),
                          @"annotationCreationActive" : @(isAnnotationToolBarVisible),
                          @"affectedPageIndex": @(pageIndex),
                          @"annotationEditingActive" : @(hasSelectedAnnotations),
                          @"textSelectionActive" : @(hasSelectedText),
                          @"formEditingActive" : @(isFormEditingActive)
    };
    if (self.onStateChanged) {
        self.onStateChanged(stateDict);
    }
    if ([self.delegate respondsToSelector:@selector(pspdfView:didChangeState:)]) {
      [self.delegate pspdfView:self didChangeState:stateDict];
    }
}

- (NSArray <NSString *> *)buttonItemsStringFromUIBarButtonItems:(NSArray <UIBarButtonItem *> *)barButtonItems {
  NSMutableArray *barButtonItemsString = [NSMutableArray new];
  [barButtonItems enumerateObjectsUsingBlock:^(UIBarButtonItem * _Nonnull barButtonItem, NSUInteger idx, BOOL * _Nonnull stop) {
    NSString *buttonNameString = [RCTConvert stringBarButtonItemFrom:barButtonItem forViewController:self.pdfController];
    if (buttonNameString) {
        [barButtonItemsString addObject:buttonNameString];
    } else {
        NSString *customId = [self findCustomButtonID:barButtonItem];
        if (customId != nil) {
            [barButtonItemsString addObject:customId];
        }
    }
  }];
  return [barButtonItemsString copy];
}

- (NSString *)findCustomButtonID:(UIBarButtonItem *)barButton {
    NSString *foundKey = nil;
    NSArray *keys = [[_sessionStorage getBarButtonItems] allKeys];
    for (NSString *key in keys) {
        if ([[_sessionStorage getBarButtonItems] objectForKey:key] == barButton) {
            foundKey = key;
            break;
        }
    }
    return foundKey;
}

- (void)handleCustomBarButtonEvent:(id)sender {
    UIBarButtonItem *barButton = (UIBarButtonItem *)sender;
    if (self.onCustomToolbarButtonTapped) {
        NSString *customId = [self findCustomButtonID:barButton];
        if (customId != nil) {
            self.onCustomToolbarButtonTapped(@{ @"id" : customId });
        }
    }
    NSString *customId = [self findCustomButtonID:barButton];
    if (customId && [self.delegate respondsToSelector:@selector(pspdfView:didTapCustomToolbarButtonWithId:)]) {
        [self.delegate pspdfView:self didTapCustomToolbarButtonWithId:customId];
    }
}

- (void)handleCustomAnnotationContextualMenuItemEvent:(id)sender {
    UIAction *actionButton = (UIAction *)sender;
    if (self.onCustomAnnotationContextualMenuItemTapped) {
        NSString *customId = actionButton.identifier;
        if (customId != nil) {
            self.onCustomAnnotationContextualMenuItemTapped(@{ @"id" : customId });
        }
    }
    NSString *customId = actionButton.identifier;
    if (customId && [self.delegate respondsToSelector:@selector(pspdfView:didTapCustomAnnotationMenuItemWithId:)]) {
        [self.delegate pspdfView:self didTapCustomAnnotationMenuItemWithId:customId];
    }
}

- (void)updatePageIndex:(PSPDFPageIndex)pageIndex {
    dispatch_async(dispatch_get_main_queue(), ^{
        self.pdfController.pageIndex = pageIndex;
    });
}

// MARK - Delegates

- (void)didReceiveAnnotationChangeWithChange:(NSString *)change annotations:(NSArray<PSPDFAnnotation *> *)annotations {
    
    NSArray <NSDictionary *> *annotationsJSON = [RCTConvert instantJSONFromAnnotations:annotations error:NULL];
    NSNotification *notification = [[NSNotification alloc] initWithName:PSPDFAnnotationsAddedNotification
                                                                 object:annotations
                                                               userInfo:nil];
    [NutrientNotificationCenter.shared annotationsChangedWithNotification:notification
                                                               documentID:self.pdfController.document.documentIdString
                                                              componentID:self.componentID];
    
    if ([self.delegate respondsToSelector:@selector(pspdfView:didChangeAnnotationsWithChange:annotationsJSONString:)]) {
        NSError *err = nil;
        NSData *jsonData = [NSJSONSerialization dataWithJSONObject:annotationsJSON options:0 error:&err];
        NSString *jsonString = jsonData ? [[NSString alloc] initWithData:jsonData encoding:NSUTF8StringEncoding] : @"[]";
        [self.delegate pspdfView:self didChangeAnnotationsWithChange:change annotationsJSONString:jsonString];
    } else if (self.onAnnotationsChanged) {
        self.onAnnotationsChanged(@{ @"change" : change, @"annotations" : annotationsJSON });
    }
}

- (void)reloadControllerData {
    dispatch_async(dispatch_get_main_queue(), ^{
        [self.pdfController reloadData];
    });
}

@end

@implementation RCTPSPDFKitViewController

- (void)viewWillTransitionToSize:(CGSize)newSize withTransitionCoordinator:(id<UIViewControllerTransitionCoordinator>)coordinator {
  [super viewWillTransitionToSize:newSize withTransitionCoordinator:coordinator];
  
  /* Workaround for internal issue 25653:
   We re-apply the current view state to workaround an issue where the last page view would be layed out incorrectly
   in single page mode and scroll per spread page trasition after device rotation.

   We do this because the `PSPDFViewController` is not embedded as recommended in
   https://nutrient.io/guides/ios/current/customizing-the-interface/embedding-the-pdfviewcontroller-inside-a-custom-container-view-controller
   and because React Native itself handles the React Native view.

   TL;DR: We are adding the `PSPDFViewController` to `RCTPSPDFKitView` and not to the container controller's view.
   */
  [coordinator animateAlongsideTransition:NULL completion:^(id<UIViewControllerTransitionCoordinatorContext> context) {
    [self applyViewState:self.viewState animateIfPossible:NO];
  }];
}

- (BOOL)resolutionManager:(PSPDFConflictResolutionManager *)manager shouldPerformAutomaticResolutionForForDocument:(PSPDFDocument *)document dataProvider:(id<PSPDFCoordinatedFileDataProviding>)dataProvider conflictType:(PSPDFFileConflictType)type resolution:(inout PSPDFFileConflictResolution *)resolution {
        
    NSString *conflictResolution = [_sessionStorage getFileConflictResolution];

    if ([conflictResolution isEqualToString:@"default"]) {
        return [super resolutionManager:manager shouldPerformAutomaticResolutionForForDocument:document dataProvider:dataProvider conflictType:type resolution:resolution];
    } else if ([conflictResolution isEqualToString:@"close"]) {
        *resolution = PSPDFFileConflictResolutionClose;
        return YES;
    } else if ([conflictResolution isEqualToString:@"save"]) {
        *resolution = PSPDFFileConflictResolutionSave;
        return YES;
    } else if ([conflictResolution isEqualToString:@"reload"]) {
        *resolution = PSPDFFileConflictResolutionReload;
        return YES;
    }
    return NO;
}

@end
