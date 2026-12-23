<?php

use Illuminate\Database\Migrations\Migration;
use Illuminate\Support\Facades\DB;

/**
 * "Tagged" videos: a normal user's video that tags a restaurant without a
 * star rating. They show on the restaurant's Tagged tab and don't count
 * towards its rating or reviews.
 */
return new class extends Migration
{
    public function up(): void
    {
        if (DB::getDriverName() === 'mysql') {
            DB::statement("ALTER TABLE video_reviews MODIFY type ENUM('review','restaurant_post','holiday_poster','tagged') NOT NULL DEFAULT 'review'");
        }
    }

    public function down(): void
    {
        if (DB::getDriverName() === 'mysql') {
            // Tagged videos become plain review videos (still without a rating).
            DB::table('video_reviews')->where('type', 'tagged')->update(['type' => 'review']);
            DB::statement("ALTER TABLE video_reviews MODIFY type ENUM('review','restaurant_post','holiday_poster') NOT NULL DEFAULT 'review'");
        }
    }
};
