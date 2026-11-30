import { captureMobileError, withMobileErrorReporting } from "@/lib/error-reporting";
export { ErrorBoundary } from "@/lib/error-boundary";
import "@/globals.css";
import { MutationCache, QueryCache, QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { QueryCacheNotifyEvent } from "@tanstack/query-core";
import { StatusBar } from "expo-status-bar";
import React, { useEffect } from "react";
import { Uniwind } from "uniwind";
import { ToastProvider } from "@/components/ui/toast";
import { UndoProvider } from "@/components/ui/undo-banner";
import { GestureHandlerRootView } from "react-native-gesture-handler";
import { Slot } from "expo-router";
import { AppState, Platform } from "react-native";
import type { AppStateStatus } from "react-native";
import { focusManager } from "@tanstack/react-query";
import { useDrizzleStudioInspector, useAnalyticsScreenTracking } from "@/hooks";
import { SafeAreaProvider } from "react-native-safe-area-context";
import { ReducedMotionConfig, ReduceMotion } from "react-native-reanimated";
import { useFastAnimations } from "@/store";

function onAppStateChange(status: AppStateStatus) {
  if (Platform.OS !== "web") {
    focusManager.setFocused(status === "active");
  }
}
// Always use dark theme
Uniwind.setTheme("dark");

export const queryClient = new QueryClient({
  queryCache: new QueryCache({ onError: (error) => captureMobileError(error, "query") }),
  mutationCache: new MutationCache({ onError: (error) => captureMobileError(error, "mutation") }),
  defaultOptions: {
    queries: {
      staleTime: 1000 * 30, // 30 seconds
      retry: false,
      refetchOnMount: (query) => {
        const queryKey = query.queryKey;
        const isStaticQuery = Array.isArray(queryKey) && queryKey[0] === "static";
        return isStaticQuery ? false : true;
      },
    },
    mutations: {
      retry: false,
    },
  },
});

async function checkGuide() {
  const { refreshMichelinCatalog } = await import("@/services/michelin-catalog");
  if (await refreshMichelinCatalog()) {
    await Promise.all(
      [
        ["michelinMapViewport"],
        ["michelinRestaurantSearch"],
        ["static", "michelinRestaurants"],
        ["static", "nearbyMichelin"],
        ["review", "pendingVisits"],
        ["visits"],
        ["restaurants"],
        ["confirmedRestaurants"],
        ["importableCalendarEvents"],
        ["wrapped"],
        ["stats"],
      ].map((queryKey) => queryClient.invalidateQueries({ queryKey })),
    );
  }
}
function backgroundCheck() {
  void checkGuide().catch((error) => console.warn("[MichelinDB] Guide update deferred:", error));
}

function RootLayout() {
  useDrizzleStudioInspector();
  useAnalyticsScreenTracking();
  const fastAnimations = useFastAnimations();

  useEffect(() => {
    if (Platform.OS === "web") {
      return;
    }
    backgroundCheck();
    const resume = AppState.addEventListener("change", (status) => {
      if (status === "active") {
        backgroundCheck();
      }
    });
    return () => resume.remove();
  }, []);

  useEffect(() => {
    const subscription = AppState.addEventListener("change", onAppStateChange);

    return () => subscription.remove();
  }, []);

  useEffect(() => {
    if (!__DEV__) {
      return;
    }
    const queryCache = queryClient.getQueryCache();
    const fetchStartTimes = new Map<string, number>();
    const lastFetchStatus = new Map<string, string>();
    const unsubscribe = queryCache.subscribe((event?: QueryCacheNotifyEvent) => {
      const query = event?.query;
      if (!query) {
        return;
      }

      const queryHash = query.queryHash;
      const fetchStatus = query.state.fetchStatus;
      const previousFetchStatus = lastFetchStatus.get(queryHash);

      if (fetchStatus === "fetching" && previousFetchStatus !== "fetching") {
        fetchStartTimes.set(queryHash, Date.now());
      }

      if (fetchStatus !== "fetching" && previousFetchStatus === "fetching") {
        const startedAt = fetchStartTimes.get(queryHash);
        if (startedAt !== undefined) {
          const durationMs = Date.now() - startedAt;
          const queryLabel = JSON.stringify(query.queryKey);
          console.info(`[ReactQuery] ${queryLabel} ${query.state.status} in ${durationMs}ms`);
          fetchStartTimes.delete(queryHash);
        }
      }

      lastFetchStatus.set(queryHash, fetchStatus);
    });

    return () => unsubscribe();
  }, []);

  return (
    <SafeAreaProvider>
      <ReducedMotionConfig mode={fastAnimations ? ReduceMotion.Always : ReduceMotion.System} />
      <QueryClientProvider client={queryClient}>
        <GestureHandlerRootView style={{ flex: 1 }}>
          <ToastProvider>
            <UndoProvider>
              <Slot />
              {/* {__DEV__ && <FloatingDevTools disableHints />} */}
            </UndoProvider>
          </ToastProvider>
        </GestureHandlerRootView>
        <StatusBar style={"light"} />
      </QueryClientProvider>
    </SafeAreaProvider>
  );
}

export default withMobileErrorReporting(RootLayout);
