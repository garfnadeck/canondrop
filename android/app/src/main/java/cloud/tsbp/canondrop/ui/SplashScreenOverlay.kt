package cloud.tsbp.canondrop.ui

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.FastOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.scale
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import cloud.tsbp.canondrop.BuildConfig
import cloud.tsbp.canondrop.ui.theme.CanonRed
import cloud.tsbp.canondrop.ui.theme.LocalStudioPalette
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
fun SplashScreenOverlay(onFinished: () -> Unit) {
    val palette = LocalStudioPalette.current
    val isLight = palette.isLight
    val canonLRed = Color(0xFFE51A2E)

    val emblemScale = remember { Animatable(0.92f) }
    val emblemAlpha = remember { Animatable(0f) }
    val lineScaleX = remember { Animatable(0f) }
    val progress = remember { Animatable(0f) }

    LaunchedEffect(Unit) {
        launch {
            emblemScale.animateTo(1f, animationSpec = tween(550, easing = FastOutSlowInEasing))
        }
        launch {
            emblemAlpha.animateTo(1f, animationSpec = tween(500, easing = FastOutSlowInEasing))
        }
        launch {
            delay(150)
            lineScaleX.animateTo(1f, animationSpec = tween(600, easing = FastOutSlowInEasing))
        }
        launch {
            progress.animateTo(1f, animationSpec = tween(950, easing = FastOutSlowInEasing))
        }
        delay(1050)
        onFinished()
    }

    Box(
        modifier = Modifier
            .fillMaxSize()
            .background(palette.background)
            .safeDrawingPadding()
            .padding(vertical = 44.dp, horizontal = 24.dp)
    ) {
        Text(
            text = "STUDIO EDITION",
            fontSize = 10.sp,
            fontFamily = FontFamily.Monospace,
            fontWeight = FontWeight.Medium,
            letterSpacing = 3.2.sp,
            color = palette.textSecondary.copy(alpha = 0.78f),
            modifier = Modifier
                .align(Alignment.TopCenter)
                .alpha(emblemAlpha.value)
        )

        Column(
            modifier = Modifier
                .align(Alignment.Center)
                .scale(emblemScale.value)
                .alpha(emblemAlpha.value),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(18.dp)
        ) {
            Surface(
                modifier = Modifier.size(80.dp),
                shape = RoundedCornerShape(20.dp),
                color = if (isLight) Color(0xFF1A1A20) else palette.card,
                border = BorderStroke(
                    1.dp,
                    if (isLight) Color.Black.copy(alpha = 0.14f) else palette.border
                ),
                shadowElevation = if (isLight) 8.dp else 14.dp
            ) {
                Box(contentAlignment = Alignment.Center) {
                    Canvas(modifier = Modifier.size(54.dp)) {
                        val cx = size.width / 2f
                        val cy = size.height / 2f
                        val r = size.minDimension * 0.39f

                        // Iconic Canon L Red Ring
                        drawCircle(
                            color = canonLRed,
                            radius = r,
                            center = Offset(cx, cy),
                            style = Stroke(width = 3.4.dp.toPx(), cap = StrokeCap.Round)
                        )

                        // Crisp white transfer arrow + baseline
                        val strokePx = 3.0.dp.toPx()
                        val arrowPath = Path().apply {
                            moveTo(cx, cy - r * 0.44f)
                            lineTo(cx, cy + r * 0.24f)
                            moveTo(cx - r * 0.30f, cy - r * 0.02f)
                            lineTo(cx, cy + r * 0.27f)
                            lineTo(cx + r * 0.30f, cy - r * 0.02f)
                            moveTo(cx - r * 0.34f, cy + r * 0.46f)
                            lineTo(cx + r * 0.34f, cy + r * 0.46f)
                        }
                        drawPath(
                            path = arrowPath,
                            color = Color.White,
                            style = Stroke(
                                width = strokePx,
                                cap = StrokeCap.Round,
                                join = StrokeJoin.Round
                            )
                        )
                    }
                }
            }

            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text(
                    text = "CANONDROP",
                    fontSize = 22.sp,
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = 4.0.sp,
                    color = palette.textPrimary
                )
                Spacer(Modifier.height(10.dp))
                Box(
                    modifier = Modifier
                        .width(44.dp)
                        .height(2.dp)
                        .graphicsLayer { scaleX = lineScaleX.value.coerceAtLeast(0.001f) }
                        .alpha(lineScaleX.value)
                        .background(CanonRed)
                )
            }
        }

        Column(
            modifier = Modifier
                .align(Alignment.BottomCenter)
                .fillMaxWidth(),
            horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.spacedBy(10.dp)
        ) {
            Box(
                modifier = Modifier
                    .width(160.dp)
                    .height(2.5.dp)
                    .clip(RoundedCornerShape(50))
                    .background(palette.textPrimary.copy(alpha = 0.12f))
            ) {
                Box(
                    modifier = Modifier
                        .fillMaxWidth(progress.value.coerceIn(0f, 1f))
                        .fillMaxHeight()
                        .background(CanonRed)
                )
            }
            Column(
                horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(4.dp)
            ) {
                Text(
                    text = "v${BuildConfig.VERSION_NAME} • CCAPI & LIGHTROOM",
                    fontSize = 10.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.Medium,
                    letterSpacing = 1.2.sp,
                    maxLines = 1,
                    color = palette.textSecondary.copy(alpha = 0.78f)
                )
                Text(
                    text = "BY @TSBP",
                    fontSize = 10.5.sp,
                    fontFamily = FontFamily.Monospace,
                    fontWeight = FontWeight.SemiBold,
                    letterSpacing = 2.8.sp,
                    maxLines = 1,
                    color = palette.textPrimary.copy(alpha = 0.74f)
                )
            }
        }
    }
}
