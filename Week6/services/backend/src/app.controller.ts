import { hostname } from 'node:os';
import { Controller, Get } from '@nestjs/common';

@Controller()
export class AppController {
  @Get('health')
  getHealth() {
    return {
      status: 'ok',
      service: 'backend',
      timestamp: new Date().toISOString(),
    };
  }

  @Get('info')
  getInfo() {
    return {
      service: 'backend',
      framework: 'NestJS',
      version: '1.2.0',
      release: process.env.APP_RELEASE ?? 'local', // image tag, set by Helm
      pod: hostname(), // shows which pod answered (stable or canary)
      runtime: process.version,
      timestamp: new Date().toISOString(),
    };
  }
}
