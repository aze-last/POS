<?php

namespace App\Http\Controllers\Api;

use App\Http\Controllers\Controller;
use App\Http\Requests\LoginRequest;
use App\Http\Requests\RegisterRequest;
use App\Models\User;
use App\Support\ServerMeta;
use Illuminate\Http\JsonResponse;
use Illuminate\Http\Request;
use Illuminate\Support\Facades\DB;
use Illuminate\Support\Facades\Hash;
use Illuminate\Validation\ValidationException;

/**
 * Sanctum token issuance for the Flutter clients.
 *
 * Failed logins answer 422 (never 401): the client treats 401 as "server was
 * wiped, relink and re-upload", which must not fire on a simple typo.
 */
class AuthController extends Controller
{
    public function register(RegisterRequest $request): JsonResponse
    {
        $this->assertRegistrationOpen($request);

        $user = User::create([
            'name' => trim((string) $request->input('name')),
            'email' => (string) $request->input('email'),
            'password' => (string) $request->input('password'),
        ]);

        return response()->json(
            $this->sessionPayload($user, (string) $request->input('device_id'), $request->input('device_name')),
            201,
        );
    }

    public function login(LoginRequest $request): JsonResponse
    {
        $user = User::where('email', (string) $request->input('email'))->first();

        if ($user === null || ! Hash::check((string) $request->input('password'), $user->password)) {
            throw ValidationException::withMessages([
                'email' => 'These credentials do not match our records.',
            ]);
        }

        return response()->json(
            $this->sessionPayload($user, (string) $request->input('device_id'), $request->input('device_name')),
        );
    }

    public function logout(Request $request): JsonResponse
    {
        $request->user()?->currentAccessToken()?->delete();

        return response()->json(['message' => 'Logged out.']);
    }

    /**
     * Invite policy: when REGISTRATION_INVITE_CODE is set, every new account
     * needs it; otherwise registration closes after the first account so a
     * publicly reachable server cannot be joined by strangers.
     */
    private function assertRegistrationOpen(RegisterRequest $request): void
    {
        $invite = trim((string) config('sync.registration_invite_code', ''));

        if ($invite !== '') {
            $provided = (string) $request->input('invite_code', '');

            if (! hash_equals($invite, $provided)) {
                throw ValidationException::withMessages([
                    'invite_code' => 'A valid invite code is required to create an account.',
                ]);
            }

            return;
        }

        if (DB::table('users')->exists()) {
            abort(403, 'Registration is closed. This server already has an account.');
        }
    }

    /**
     * One device, one live token: re-signing-in on the same device revokes
     * the previous token so a lost phone can be cut off without touching
     * other devices.
     */
    private function sessionPayload(User $user, string $deviceId, mixed $deviceName): array
    {
        $user->tokens()->where('device_id', $deviceId)->delete();

        $name = is_string($deviceName) && trim($deviceName) !== '' ? trim($deviceName) : 'POS device';

        $issued = $user->createToken($name);
        $issued->accessToken->device_id = $deviceId;
        $issued->accessToken->save();

        return [
            'token' => $issued->plainTextToken,
            'user' => [
                'uuid' => $user->uuid,
                'email' => $user->email,
                'name' => $user->name,
            ],
            'server_instance_id' => ServerMeta::instanceId(),
        ];
    }
}
