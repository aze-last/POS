<?php

namespace Tests\Feature;

use App\Models\User;
use Illuminate\Foundation\Testing\RefreshDatabase;
use Illuminate\Support\Facades\Hash;

class AuthEndpointsTest extends SyncTestCase
{
    use RefreshDatabase;

    public function test_register_returns_session_payload(): void
    {
        $response = $this->postJson('/api/v1/auth/register', [
            'name' => 'Stall Owner',
            'email' => 'owner@example.test',
            'password' => 'super-secret-1',
            'device_id' => 'device-A',
            'device_name' => 'Pixel 8',
        ]);

        $response->assertCreated()
            ->assertJsonPath('user.email', 'owner@example.test')
            ->assertJsonPath('user.name', 'Stall Owner')
            ->assertJsonPath('server_instance_id', fn (string $v) => $v !== '');

        $this->assertIsString($response->json('token'));
        $this->assertNotSame('', $response->json('token'));
        $this->assertIsString($response->json('user.uuid'));

        $user = User::whereEmail('owner@example.test')->first();
        $this->assertNotNull($user);
        $this->assertNotNull($user->uuid);
    }

    public function test_registered_token_authenticates_sync_endpoints(): void
    {
        $token = $this->postJson('/api/v1/auth/register', [
            'name' => 'Stall Owner',
            'email' => 'owner@example.test',
            'password' => 'super-secret-1',
            'device_id' => 'device-A',
        ])->json('token');

        $this->withToken($token)
            ->getJson('/api/v1/sync/pull?since_seq=0&limit=10')
            ->assertOk();
    }

    public function test_register_requires_invite_code_when_configured(): void
    {
        config(['sync.registration_invite_code' => 'MANGO-2026']);

        $this->postJson('/api/v1/auth/register', $this->registerBody())
            ->assertStatus(422);

        $this->postJson('/api/v1/auth/register', $this->registerBody([
            'invite_code' => 'wrong',
        ]))->assertStatus(422);

        $this->postJson('/api/v1/auth/register', $this->registerBody([
            'invite_code' => 'MANGO-2026',
        ]))->assertCreated();
    }

    public function test_registration_closes_after_first_account_without_invite(): void
    {
        User::factory()->create();

        $response = $this->postJson('/api/v1/auth/register', $this->registerBody());

        $response->assertStatus(403);
        $this->assertStringContainsStringIgnoringCase(
            'registration',
            (string) $response->json('message'),
        );
    }

    public function test_register_rejects_duplicate_email_and_bad_input(): void
    {
        $this->postJson('/api/v1/auth/register', $this->registerBody())->assertCreated();

        $this->postJson('/api/v1/auth/register', $this->registerBody())
            ->assertStatus(422)
            ->assertJsonValidationErrors(['email']);

        $this->postJson('/api/v1/auth/register', $this->registerBody([
            'password' => 'short',
        ]))->assertStatus(422)
            ->assertJsonValidationErrors(['password']);

        $this->postJson('/api/v1/auth/register', $this->registerBody([
            'device_id' => null,
        ]))->assertStatus(422)
            ->assertJsonValidationErrors(['device_id']);
    }

    public function test_login_returns_session_payload(): void
    {
        User::factory()->create([
            'email' => 'owner@example.test',
            'password' => Hash::make('super-secret-1'),
        ]);

        $response = $this->postJson('/api/v1/auth/login', [
            'email' => 'owner@example.test',
            'password' => 'super-secret-1',
            'device_id' => 'device-A',
            'device_name' => 'Pixel 8',
        ]);

        $response->assertOk()
            ->assertJsonPath('user.email', 'owner@example.test')
            ->assertJsonPath('server_instance_id', fn (string $v) => $v !== '');
        $this->assertIsString($response->json('token'));
    }

    public function test_login_rejects_bad_credentials_without_401(): void
    {
        User::factory()->create([
            'email' => 'owner@example.test',
            'password' => Hash::make('super-secret-1'),
        ]);

        // 401 would trigger the client's relink flow; a failed sign-in must
        // surface as a validation error instead.
        $this->postJson('/api/v1/auth/login', [
            'email' => 'owner@example.test',
            'password' => 'wrong-password',
            'device_id' => 'device-A',
        ])->assertStatus(422);

        $this->postJson('/api/v1/auth/login', [
            'email' => 'ghost@example.test',
            'password' => 'wrong-password',
            'device_id' => 'device-A',
        ])->assertStatus(422);
    }

    public function test_login_revokes_previous_token_for_same_device(): void
    {
        $user = User::factory()->create([
            'email' => 'owner@example.test',
            'password' => Hash::make('super-secret-1'),
        ]);

        $first = $this->postJson('/api/v1/auth/login', [
            'email' => 'owner@example.test',
            'password' => 'super-secret-1',
            'device_id' => 'device-A',
        ])->json('token');

        $this->withToken($first)->getJson('/api/v1/sync/pull?since_seq=0')->assertOk();

        $second = $this->postJson('/api/v1/auth/login', [
            'email' => 'owner@example.test',
            'password' => 'super-secret-1',
            'device_id' => 'device-A',
        ])->json('token');

        $this->withToken($first)->getJson('/api/v1/sync/pull?since_seq=0')->assertUnauthorized();
        $this->withToken($second)->getJson('/api/v1/sync/pull?since_seq=0')->assertOk();
    }

    public function test_logout_revokes_current_token_only(): void
    {
        $user = User::factory()->create();

        $a = $this->bearerFor($user, 'device-A');
        $b = $this->bearerFor($user, 'device-B');

        $this->withToken($a)->postJson('/api/v1/auth/logout')->assertOk();

        $this->withToken($a)->getJson('/api/v1/sync/pull?since_seq=0')->assertUnauthorized();
        $this->withToken($b)->getJson('/api/v1/sync/pull?since_seq=0')->assertOk();
    }

    private function registerBody(array $overrides = []): array
    {
        return array_merge([
            'name' => 'Second Owner',
            'email' => 'second@example.test',
            'password' => 'super-secret-2',
            'device_id' => 'device-B',
        ], $overrides);
    }
}
