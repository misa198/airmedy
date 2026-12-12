package me.misa198.airmedy.sync

import android.content.Context
import androidx.room.Room
import androidx.test.core.app.ApplicationProvider
import androidx.test.ext.junit.runners.AndroidJUnit4
import java.util.UUID
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class SyncPlanMigrationTest {
    private val context = ApplicationProvider.getApplicationContext<Context>()

    @Test
    fun opensV13AndBackfillsLibraryAnalysisFlag() {
        val name = "plan-migration-${UUID.randomUUID()}.db"
        fun open() = Room.databaseBuilder(context, SyncDatabase::class.java, name)
            .addMigrations(SyncDatabase.Migration13To14)
            .build()
        try {
            open().useDatabase { room ->
                val database = room.openHelper.writableDatabase
                database.execSQL("DROP TABLE sync_plans")
                database.execSQL("CREATE TABLE sync_plans (planId TEXT NOT NULL, desktopId TEXT NOT NULL, manifestJson TEXT NOT NULL, state TEXT NOT NULL, active INTEGER NOT NULL, PRIMARY KEY(planId))")
                database.execSQL("""INSERT INTO sync_plans VALUES ('old', 'desktop', '{"library_analysis_enabled":false}', 'active', 0)""")
                database.execSQL("""INSERT INTO sync_plans VALUES ('current', 'desktop', '{"plan_id":"current","library_analysis_enabled":true}', 'active', 1)""")
                database.version = 13
            }
            open().useDatabase { room ->
                runBlocking {
                    assertEquals(true, AndroidLibrarySyncStore(room, context.cacheDir).libraryAnalysisEnabled.first())
                }
            }
        } finally {
            context.deleteDatabase(name)
        }
    }

    private inline fun SyncDatabase.useDatabase(block: (SyncDatabase) -> Unit) {
        try {
            block(this)
        } finally {
            close()
        }
    }
}
