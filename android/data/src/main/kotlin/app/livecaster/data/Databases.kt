package app.livecaster.data

import android.content.Context
import androidx.room3.Room
import app.livecaster.data.db.HistoryDatabase
import app.livecaster.data.db.Opened
import app.livecaster.data.db.StudioDatabase
import app.livecaster.data.db.openDatabase
import java.io.File
import kotlinx.coroutines.CoroutineDispatcher

internal suspend fun openHistory(context: Context, file: File, io: CoroutineDispatcher): Opened<HistoryDatabase> =
    openDatabase(context, file, HistoryDatabase.VERSION, io) { Room.databaseBuilder<HistoryDatabase>(context, file.path) }

internal suspend fun openStudio(context: Context, file: File, io: CoroutineDispatcher): Opened<StudioDatabase> =
    openDatabase(context, file, StudioDatabase.VERSION, io) { Room.databaseBuilder<StudioDatabase>(context, file.path) }
