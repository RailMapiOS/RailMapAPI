import Vapor
import LocomoSwift

// configures your application
public func configure(_ app: Application) async throws {
    // uncomment to serve files from /Public folder
    // app.middleware.use(FileMiddleware(publicDirectory: app.directory.publicDirectory))

    // Initialize shared services (singletons)
    let registry = DataSourceRegistry.configured(logger: app.logger)
    let feedManager = FeedManager(logger: app.logger, maxStopTimes: registry.maxStopTimes)
    let realtimeFeeds = RealtimeFeeds(feedManager: feedManager)

    try routes(app, feedManager: feedManager, realtimeFeeds: realtimeFeeds, registry: registry)
}
