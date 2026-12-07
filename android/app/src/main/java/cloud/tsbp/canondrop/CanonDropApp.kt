package cloud.tsbp.canondrop

import android.app.Application
import cloud.tsbp.canondrop.core.TransferRepository

class CanonDropApp : Application() {
    lateinit var repository: TransferRepository
        private set

    override fun onCreate() {
        super.onCreate()
        repository = TransferRepository(this)
    }
}
