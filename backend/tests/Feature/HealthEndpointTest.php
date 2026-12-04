<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;

class HealthEndpointTest extends SyncTestCase
{
    use RefreshDatabase;

    public function test_reports_health_without_authentication(): void
    {
        $response = $this->getJson('/api/v1/health');

        $response->assertOk()
            ->assertJsonPath('status', 'ok')
            ->assertJsonPath('api_version', '1')
            ->assertJsonPath('has_users', false);

        $instanceId = $response->json('server_instance_id');
        $this->assertIsString($instanceId);
        $this->assertNotSame('', $instanceId);
    }

    public function test_reports_has_users_once_an_account_exists(): void
    {
        User::factory()->create();

        $this->getJson('/api/v1/health')
            ->assertOk()
            ->assertJsonPath('has_users', true);
    }

    public function test_keeps_server_instance_id_stable_across_calls(): void
    {
        $first = $this->getJson('/api/v1/health')->json('server_instance_id');
        $second = $this->getJson('/api/v1/health')->json('server_instance_id');

        $this->assertSame($first, $second);
    }
}
