import React, { createContext, useContext, useEffect, useRef, useState, type ReactNode } from 'react';
import { StackActions, useNavigation, useNavigationState, useRoute, type ParamListBase } from '@react-navigation/native';
import { createNativeStackNavigator, type NativeStackNavigationProp } from '@react-navigation/native-stack';
import { pushScreenOptions } from './options';
import { replacementDirection, stateTransition } from './stateTransition';

const Stack = createNativeStackNavigator();
type Flow = {
  activePage: string;
  pages: readonly string[];
  basePage?: string;
  overlayPage?: string;
  onOverlayDismiss?: () => void;
  renderPage: (page: string) => ReactNode;
};
const Context = createContext<(Flow & { transitioning: boolean }) | null>(null);

export function StateDrivenStack(props: Flow) {
  const [transitioning, setTransitioning] = useState(false);
  const initial = useRef(props.activePage).current;
  return <Context.Provider value={{ ...props, transitioning }}>
    <Stack.Navigator initialRouteName={initial} screenOptions={({ route }) => ({
      ...pushScreenOptions,
      animationTypeForReplace: replacementDirection(route.name, props.activePage, props.pages),
      // Only help has a safe interactive back destination. Leaving an active
      // hardware operation is handled by its explicit back action and cleanup.
      gestureEnabled: route.name === props.overlayPage,
    })} screenListeners={({ route }) => ({
      transitionStart: () => setTransitioning(true),
      transitionEnd: () => setTransitioning(false),
      beforeRemove: () => {
        if (route.name === props.overlayPage && props.activePage === props.overlayPage) props.onOverlayDismiss?.();
      },
    })}>
      {props.pages.map(name => <Stack.Screen key={name} name={name} component={StatePage} />)}
    </Stack.Navigator>
  </Context.Provider>;
}
function StatePage() {
  const flow = useContext(Context)!;
  const route = useRoute();
  const navigation = useNavigation<NativeStackNavigationProp<ParamListBase>>();
  const focusedKey = useNavigationState(state => state.routes[state.index]?.key);
  const snapshot = useRef<ReactNode>(null);
  // Keep the departing screen's last UI throughout the native transition.
  if (route.name === flow.activePage || snapshot.current === null) snapshot.current = flow.renderPage(route.name);
  useEffect(() => {
    if (focusedKey !== route.key || flow.transitioning) return;
    const action = stateTransition(route.name, flow.activePage, flow.basePage, flow.overlayPage);
    if (action === 'push') navigation.dispatch(StackActions.push(flow.activePage));
    else if (action === 'pop') {
      // A direct onboarding entry has no home screen beneath it. Never let
      // canGoBack() bubble to an unrelated parent navigator in that case.
      if (navigation.getState().index > 0) navigation.goBack();
      else navigation.dispatch(StackActions.replace(flow.activePage));
    }
    else if (action === 'replace') navigation.dispatch(StackActions.replace(flow.activePage));
  }, [flow.activePage, flow.basePage, flow.overlayPage, flow.transitioning, focusedKey, navigation, route.key, route.name]);
  return snapshot.current;
}
