import { MiddlewareConsumer, Module, NestModule } from '@nestjs/common';
import { APP_INTERCEPTOR } from '@nestjs/core';
import { AppController } from './app.controller';
import { ChaosController } from './chaos/chaos.controller';
import { MetricsController } from './metrics/metrics.controller';
import { MetricsMiddleware } from './metrics/metrics.middleware';
import { FaultInterceptor } from './release/fault.interceptor';

@Module({
  controllers: [AppController, MetricsController, ChaosController],
  providers: [{ provide: APP_INTERCEPTOR, useClass: FaultInterceptor }],
})
export class AppModule implements NestModule {
  configure(consumer: MiddlewareConsumer): void {
    consumer.apply(MetricsMiddleware).forRoutes('*');
  }
}
