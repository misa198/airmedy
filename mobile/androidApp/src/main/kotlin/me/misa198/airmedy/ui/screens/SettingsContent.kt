package me.misa198.airmedy.ui.screens

import androidx.compose.foundation.layout.Column
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import me.misa198.airmedy.R
import me.misa198.airmedy.ui.components.ActionList
import me.misa198.airmedy.ui.components.ActionListContainerStyle
import me.misa198.airmedy.ui.components.ActionListItem
import me.misa198.airmedy.ui.components.MaterialSymbols
import me.misa198.airmedy.ui.theme.SettingsIconTint

internal val SettingsSectionSpacing = 20.dp

@Composable
internal fun SettingsContent(
    onAppearanceSelected: () -> Unit,
    onPlaybackSelected: () -> Unit,
    onSyncSelected: () -> Unit,
    onIntegrationSelected: () -> Unit,
    onAboutSelected: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Column(modifier = modifier) {
        ActionList(
            items = listOf(
                ActionListItem(
                    R.string.settings_appearance,
                    leadingSymbol = MaterialSymbols.Palette,
                    leadingIconBackground = SettingsIconTint.Appearance,
                    onClick = onAppearanceSelected,
                ),
                ActionListItem(
                    R.string.settings_sync,
                    leadingSymbol = MaterialSymbols.Refresh,
                    leadingIconBackground = SettingsIconTint.Sync,
                    onClick = onSyncSelected,
                ),
                ActionListItem(
                    R.string.settings_playback,
                    leadingSymbol = MaterialSymbols.Subwoofer,
                    leadingIconBackground = SettingsIconTint.Playback,
                    onClick = onPlaybackSelected,
                ),
                ActionListItem(
                    R.string.settings_integration,
                    leadingSymbol = MaterialSymbols.Extension,
                    leadingIconBackground = SettingsIconTint.Integration,
                    onClick = onIntegrationSelected,
                ),
                ActionListItem(
                    R.string.settings_about,
                    leadingSymbol = MaterialSymbols.Info,
                    leadingIconBackground = SettingsIconTint.About,
                    onClick = onAboutSelected,
                ),
            ),
            containerStyle = ActionListContainerStyle.Card,
        )
    }
}
