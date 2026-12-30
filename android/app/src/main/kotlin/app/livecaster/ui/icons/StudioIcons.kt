/*
 * Copyright 2024 The Android Open Source Project
 *
 * Licensed under the Apache License, Version 2.0 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *      http://www.apache.org/licenses/LICENSE-2.0
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */

package app.livecaster.ui.icons

import androidx.compose.ui.graphics.vector.ImageVector
import app.livecaster.ui.icons.AppIcons.icon
import app.livecaster.ui.icons.AppIcons.shape

/** YouTube まわりの画面で使う絵。出所と決まりは [AppIcons] と同じ。 */
object StudioIcons {
    val ThumbUp: ImageVector by lazy {
        icon("ThumbUp") {
            shape {
                moveTo(13.12f, 2.06f); lineTo(7.58f, 7.6f); curveToRelative(-0.37f, 0.37f, -0.58f, 0.88f, -0.58f, 1.41f)
                verticalLineTo(19.0f); curveToRelative(0.0f, 1.1f, 0.9f, 2.0f, 2.0f, 2.0f); horizontalLineToRelative(9.0f)
                curveToRelative(0.8f, 0.0f, 1.52f, -0.48f, 1.84f, -1.21f); lineToRelative(3.26f, -7.61f)
                curveTo(23.94f, 10.2f, 22.49f, 8.0f, 20.34f, 8.0f); horizontalLineToRelative(-5.65f)
                lineToRelative(0.95f, -4.58f); curveToRelative(0.1f, -0.5f, -0.05f, -1.01f, -0.41f, -1.37f)
                curveToRelative(-0.59f, -0.58f, -1.53f, -0.58f, -2.11f, 0.01f); close(); moveTo(3.0f, 21.0f)
                curveToRelative(1.1f, 0.0f, 2.0f, -0.9f, 2.0f, -2.0f); verticalLineToRelative(-8.0f)
                curveToRelative(0.0f, -1.1f, -0.9f, -2.0f, -2.0f, -2.0f); reflectiveCurveToRelative(-2.0f, 0.9f, -2.0f, 2.0f)
                verticalLineToRelative(8.0f); curveToRelative(0.0f, 1.1f, 0.9f, 2.0f, 2.0f, 2.0f); close()
            }
        }
    }

    val CalendarMonth: ImageVector by lazy {
        icon("CalendarMonth") {
            shape {
                moveTo(17.0f, 2.0f); curveToRelative(-0.55f, 0.0f, -1.0f, 0.45f, -1.0f, 1.0f); verticalLineToRelative(1.0f)
                horizontalLineTo(8.0f); verticalLineTo(3.0f); curveToRelative(0.0f, -0.55f, -0.45f, -1.0f, -1.0f, -1.0f)
                reflectiveCurveTo(6.0f, 2.45f, 6.0f, 3.0f); verticalLineToRelative(1.0f); horizontalLineTo(5.0f)
                curveTo(3.89f, 4.0f, 3.01f, 4.9f, 3.01f, 6.0f); lineTo(3.0f, 20.0f)
                curveToRelative(0.0f, 1.1f, 0.89f, 2.0f, 2.0f, 2.0f); horizontalLineToRelative(14.0f)
                curveToRelative(1.1f, 0.0f, 2.0f, -0.9f, 2.0f, -2.0f); verticalLineTo(6.0f)
                curveToRelative(0.0f, -1.1f, -0.9f, -2.0f, -2.0f, -2.0f); horizontalLineToRelative(-1.0f)
                verticalLineTo(3.0f); curveTo(18.0f, 2.45f, 17.55f, 2.0f, 17.0f, 2.0f); close(); moveTo(19.0f, 20.0f)
                horizontalLineTo(5.0f); verticalLineTo(10.0f); horizontalLineToRelative(14.0f); verticalLineTo(20.0f); close()
                moveTo(11.0f, 13.0f); curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f)
                reflectiveCurveToRelative(1.0f, 0.45f, 1.0f, 1.0f); reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f)
                reflectiveCurveTo(11.0f, 13.55f, 11.0f, 13.0f); close(); moveTo(7.0f, 13.0f)
                curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f); reflectiveCurveToRelative(1.0f, 0.45f, 1.0f, 1.0f)
                reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f); reflectiveCurveTo(7.0f, 13.55f, 7.0f, 13.0f); close()
                moveTo(15.0f, 13.0f); curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f)
                reflectiveCurveToRelative(1.0f, 0.45f, 1.0f, 1.0f); reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f)
                reflectiveCurveTo(15.0f, 13.55f, 15.0f, 13.0f); close(); moveTo(11.0f, 17.0f)
                curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f); reflectiveCurveToRelative(1.0f, 0.45f, 1.0f, 1.0f)
                reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f); reflectiveCurveTo(11.0f, 17.55f, 11.0f, 17.0f); close()
                moveTo(7.0f, 17.0f); curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f)
                reflectiveCurveToRelative(1.0f, 0.45f, 1.0f, 1.0f); reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f)
                reflectiveCurveTo(7.0f, 17.55f, 7.0f, 17.0f); close(); moveTo(15.0f, 17.0f)
                curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f); reflectiveCurveToRelative(1.0f, 0.45f, 1.0f, 1.0f)
                reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f); reflectiveCurveTo(15.0f, 17.55f, 15.0f, 17.0f); close()
            }
        }
    }

    val CardGiftcard: ImageVector by lazy {
        icon("CardGiftcard") {
            shape {
                moveTo(20.0f, 6.0f); horizontalLineToRelative(-2.18f)
                curveToRelative(0.11f, -0.31f, 0.18f, -0.65f, 0.18f, -1.0f)
                curveToRelative(0.0f, -1.66f, -1.34f, -3.0f, -3.0f, -3.0f)
                curveToRelative(-1.05f, 0.0f, -1.96f, 0.54f, -2.5f, 1.35f); lineToRelative(-0.5f, 0.67f)
                lineToRelative(-0.5f, -0.68f); curveTo(10.96f, 2.54f, 10.05f, 2.0f, 9.0f, 2.0f)
                curveTo(7.34f, 2.0f, 6.0f, 3.34f, 6.0f, 5.0f); curveToRelative(0.0f, 0.35f, 0.07f, 0.69f, 0.18f, 1.0f)
                lineTo(4.0f, 6.0f); curveToRelative(-1.11f, 0.0f, -1.99f, 0.89f, -1.99f, 2.0f); lineTo(2.0f, 19.0f)
                curveToRelative(0.0f, 1.11f, 0.89f, 2.0f, 2.0f, 2.0f); horizontalLineToRelative(16.0f)
                curveToRelative(1.11f, 0.0f, 2.0f, -0.89f, 2.0f, -2.0f); lineTo(22.0f, 8.0f)
                curveToRelative(0.0f, -1.11f, -0.89f, -2.0f, -2.0f, -2.0f); close(); moveTo(15.0f, 4.0f)
                curveToRelative(0.55f, 0.0f, 1.0f, 0.45f, 1.0f, 1.0f); reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f)
                reflectiveCurveToRelative(-1.0f, -0.45f, -1.0f, -1.0f); reflectiveCurveToRelative(0.45f, -1.0f, 1.0f, -1.0f)
                close(); moveTo(9.0f, 4.0f); curveToRelative(0.55f, 0.0f, 1.0f, 0.45f, 1.0f, 1.0f)
                reflectiveCurveToRelative(-0.45f, 1.0f, -1.0f, 1.0f); reflectiveCurveToRelative(-1.0f, -0.45f, -1.0f, -1.0f)
                reflectiveCurveToRelative(0.45f, -1.0f, 1.0f, -1.0f); close(); moveTo(20.0f, 19.0f); lineTo(4.0f, 19.0f)
                verticalLineToRelative(-2.0f); horizontalLineToRelative(16.0f); verticalLineToRelative(2.0f); close()
                moveTo(20.0f, 14.0f); lineTo(4.0f, 14.0f); lineTo(4.0f, 9.0f)
                curveToRelative(0.0f, -0.55f, 0.45f, -1.0f, 1.0f, -1.0f); horizontalLineToRelative(4.08f)
                lineTo(7.6f, 10.02f); curveToRelative(-0.33f, 0.45f, -0.23f, 1.08f, 0.22f, 1.4f)
                curveToRelative(0.44f, 0.32f, 1.07f, 0.22f, 1.39f, -0.22f); lineTo(12.0f, 7.4f); lineToRelative(2.79f, 3.8f)
                curveToRelative(0.32f, 0.44f, 0.95f, 0.54f, 1.39f, 0.22f)
                curveToRelative(0.45f, -0.32f, 0.55f, -0.95f, 0.22f, -1.4f); lineTo(14.92f, 8.0f); lineTo(19.0f, 8.0f)
                curveToRelative(0.55f, 0.0f, 1.0f, 0.45f, 1.0f, 1.0f); verticalLineToRelative(5.0f); close()
            }
        }
    }

    val AdminPanelSettings: ImageVector by lazy {
        icon("AdminPanelSettings") {
            shape {
                moveTo(17.0f, 11.0f); curveToRelative(0.34f, 0.0f, 0.67f, 0.04f, 1.0f, 0.09f); verticalLineTo(7.58f)
                curveToRelative(0.0f, -0.8f, -0.47f, -1.52f, -1.2f, -1.83f); lineToRelative(-5.5f, -2.4f)
                curveToRelative(-0.51f, -0.22f, -1.09f, -0.22f, -1.6f, 0.0f); lineToRelative(-5.5f, 2.4f)
                curveTo(3.47f, 6.07f, 3.0f, 6.79f, 3.0f, 7.58f); verticalLineToRelative(3.6f)
                curveToRelative(0.0f, 4.54f, 3.2f, 8.79f, 7.5f, 9.82f)
                curveToRelative(0.55f, -0.13f, 1.08f, -0.32f, 1.6f, -0.55f)
                curveTo(11.41f, 19.47f, 11.0f, 18.28f, 11.0f, 17.0f); curveTo(11.0f, 13.69f, 13.69f, 11.0f, 17.0f, 11.0f)
                close()
            }
            shape {
                moveTo(17.0f, 13.0f); curveToRelative(-2.21f, 0.0f, -4.0f, 1.79f, -4.0f, 4.0f)
                curveToRelative(0.0f, 2.21f, 1.79f, 4.0f, 4.0f, 4.0f); reflectiveCurveToRelative(4.0f, -1.79f, 4.0f, -4.0f)
                curveTo(21.0f, 14.79f, 19.21f, 13.0f, 17.0f, 13.0f); close(); moveTo(17.0f, 14.38f)
                curveToRelative(0.62f, 0.0f, 1.12f, 0.51f, 1.12f, 1.12f)
                reflectiveCurveToRelative(-0.51f, 1.12f, -1.12f, 1.12f)
                reflectiveCurveToRelative(-1.12f, -0.51f, -1.12f, -1.12f); reflectiveCurveTo(16.38f, 14.38f, 17.0f, 14.38f)
                close(); moveTo(17.0f, 19.75f); curveToRelative(-0.93f, 0.0f, -1.74f, -0.46f, -2.24f, -1.17f)
                curveToRelative(0.05f, -0.72f, 1.51f, -1.08f, 2.24f, -1.08f)
                reflectiveCurveToRelative(2.19f, 0.36f, 2.24f, 1.08f); curveTo(18.74f, 19.29f, 17.93f, 19.75f, 17.0f, 19.75f)
                close()
            }
        }
    }
}
