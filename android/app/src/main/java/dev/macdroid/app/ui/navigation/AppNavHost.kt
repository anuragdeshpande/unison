package dev.macdroid.app.ui.navigation

import android.Manifest
import android.content.Context
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.animation.AnimatedContentScope
import androidx.compose.animation.AnimatedContentTransitionScope
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LifecycleEventEffect
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.viewmodel.compose.viewModel
import androidx.navigation.NavBackStackEntry
import androidx.navigation.NavGraphBuilder
import androidx.navigation.compose.NavHost
import androidx.navigation.compose.composable
import androidx.navigation.compose.rememberNavController
import dev.macdroid.app.AppGraph
import dev.macdroid.app.platform.Permissions
import dev.macdroid.app.service.ConnectionService
import dev.macdroid.app.ui.PromptRules
import dev.macdroid.app.ui.debug.WirelessDebugSetupScreen
import dev.macdroid.app.ui.main.MainScreen
import dev.macdroid.app.ui.notifications.NotificationsScreen
import dev.macdroid.app.ui.settings.AboutSettingsScreen
import dev.macdroid.app.ui.settings.ConnectionSettingsScreen
import dev.macdroid.app.ui.settings.FeaturesExtensionsSettingsScreen
import dev.macdroid.app.ui.settings.FilesStorageSettingsScreen
import dev.macdroid.app.ui.settings.SystemSettingsScreen
import dev.macdroid.app.ui.setup.SetupScreen
import dev.macdroid.app.ui.setup.SetupViewModel
import dev.macdroid.app.ui.tour.CoachMarkHost
import dev.macdroid.app.ui.tour.LocalTour
import dev.macdroid.app.ui.tour.TourController
import dev.macdroid.core.connection.ConnectionState
import dev.macdroid.core.protocol.Message

object Routes {
    const val SETUP = "setup"
    const val MAIN = "main"
    const val WIRELESS_DEBUG = "wireless_debug"
    const val SETTINGS_CONNECTION = "settings/connection"
    const val SETTINGS_NOTIFICATIONS = "settings/notifications"
    const val SETTINGS_FILES = "settings/files"
    const val SETTINGS_FEATURES = "settings/features"
    const val SETTINGS_SYSTEM = "settings/system"
    const val SETTINGS_ABOUT = "settings/about"
}

/** Top level: the setup wizard whenever something required is missing, otherwise the main app. */
@Composable
fun AppNavHost(graph: AppGraph) {
    val context = LocalContext.current
    val nav = rememberNavController()
    val setupViewModel: SetupViewModel = viewModel()
    val setup by setupViewModel.state.collectAsStateWithLifecycle()
    LifecycleEventEffect(Lifecycle.Event.ON_RESUME) { setupViewModel.refresh() }

    val needsSetup = setup.step != null
    val start = remember { if (needsSetup) Routes.SETUP else Routes.MAIN }
    LaunchedEffect(needsSetup) {
        val target = if (needsSetup) Routes.SETUP else Routes.MAIN
        if (nav.currentDestination?.route != target) {
            nav.navigate(target) {
                popUpTo(nav.graph.id) { inclusive = true }
                launchSingleTop = true
            }
        }
    }
    LaunchedEffect(setup.readyToConnect) {
        // Re-check the live pref: a recreated activity can see a stale setup snapshot.
        if (setup.readyToConnect && graph.uiPrefs.keepConnected) {
            ConnectionService.start(context)
        }
    }

    // The guided tour (Plan 14) spans setup and the main screens; being connected to the Mac finishes its first step.
    val tour = remember { TourController(context, setupDone = graph.uiPrefs.setupDone) }
    val connection by graph.connectionManager.state.collectAsStateWithLifecycle()
    val connected = connection is ConnectionState.Connected
    LaunchedEffect(connected, tour.current?.group) { if (connected) tour.connected() }
    // The connection notice and mirror requests need "post notifications" (Android 13+); ask once, after connecting.
    val postNotifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    LaunchedEffect(connected) {
        if (PromptRules.askToPostNotifications(connected, Permissions.needsNotifications, Permissions.hasNotifications(context), graph.uiPrefs.postNotificationsAsked)) {
            graph.uiPrefs.postNotificationsAsked = true
            postNotifications.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    LaunchedEffect(graph) {
        graph.connectionManager.incoming.collect { message ->
            if (message is Message.AdbOpenSetup) {
                nav.navigate(Routes.WIRELESS_DEBUG) { launchSingleTop = true }
            }
        }
    }

    CompositionLocalProvider(LocalTour provides tour) {
        CoachMarkHost(tour) {
            NavHost(nav, startDestination = start) {
                composable(Routes.SETUP) { SetupScreen(setupViewModel) }
                composable(Routes.MAIN) {
                    MainScreen(
                        onForget = {
                            forgetMac(context, graph)
                            setupViewModel.refresh()
                        },
                        onOpenWirelessDebug = { nav.navigate(Routes.WIRELESS_DEBUG) { launchSingleTop = true } },
                        onOpenSettingsCategory = { route -> nav.navigate(route) { launchSingleTop = true } },
                    )
                }
                slideComposable(Routes.WIRELESS_DEBUG) {
                    WirelessDebugSetupScreen(onBack = { nav.popBackStack() })
                }
                slideComposable(Routes.SETTINGS_CONNECTION) {
                    ConnectionSettingsScreen(onBack = { nav.popBackStack() })
                }
                slideComposable(Routes.SETTINGS_NOTIFICATIONS) {
                    NotificationsScreen(onBack = { nav.popBackStack() })
                }
                slideComposable(Routes.SETTINGS_FILES) {
                    FilesStorageSettingsScreen(onBack = { nav.popBackStack() })
                }
                slideComposable(Routes.SETTINGS_FEATURES) {
                    FeaturesExtensionsSettingsScreen(onBack = { nav.popBackStack() })
                }
                slideComposable(Routes.SETTINGS_SYSTEM) {
                    SystemSettingsScreen(onBack = { nav.popBackStack() })
                }
                slideComposable(Routes.SETTINGS_ABOUT) {
                    AboutSettingsScreen(
                        onBack = { nav.popBackStack() },
                        onForget = {
                            nav.popBackStack(Routes.MAIN, inclusive = false)
                            forgetMac(context, graph)
                            setupViewModel.refresh()
                        },
                        onShowTour = { nav.popBackStack(Routes.MAIN, inclusive = false) },
                    )
                }
            }
        }
    }
}

private fun NavGraphBuilder.slideComposable(
    route: String,
    content: @Composable AnimatedContentScope.(NavBackStackEntry) -> Unit,
) {
    composable(
        route = route,
        enterTransition = {
            slideIntoContainer(
                AnimatedContentTransitionScope.SlideDirection.Start,
                animationSpec = tween(280),
            ) + fadeIn(tween(220))
        },
        exitTransition = {
            slideOutOfContainer(
                AnimatedContentTransitionScope.SlideDirection.Start,
                animationSpec = tween(280),
                targetOffset = { it / 4 },
            ) + fadeOut(tween(180))
        },
        popEnterTransition = {
            slideIntoContainer(
                AnimatedContentTransitionScope.SlideDirection.End,
                animationSpec = tween(280),
                initialOffset = { it / 4 },
            ) + fadeIn(tween(220))
        },
        popExitTransition = {
            slideOutOfContainer(
                AnimatedContentTransitionScope.SlideDirection.End,
                animationSpec = tween(280),
            ) + fadeOut(tween(180))
        },
        content = content,
    )
}

/** Stops the connection and forgets the Mac; setup then shows only the pairing step. */
fun forgetMac(context: Context, graph: AppGraph) {
    ConnectionService.stop(context)
    graph.connectionManager.stop()
    graph.pairingStore.clear()
}
