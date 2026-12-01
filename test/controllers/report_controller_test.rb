# frozen_string_literal: true

require 'test_helper'

# 流量報表限管理者;index (字數統計說明頁) 例外開放。
class ReportControllerTest < ActionDispatch::IntegrationTest
  setup do
    OmniAuth.config.test_mode = true
  end

  teardown do
    OmniAuth.config.test_mode = false
    OmniAuth.config.mock_auth[:github] = nil
  end

  def sign_in(admin:, uid: '1')
    OmniAuth.config.mock_auth[:github] = OmniAuth::AuthHash.new(
      provider: 'github', uid:, info: { email: "#{uid}@example.com", name: 'A' }
    )
    get '/auth/github/callback'
    User.find_by!(provider: 'github', uid:).update!(admin:)
  end

  # --- 未登入 ---

  test '未登入時流量報表導向登入頁' do
    %i[report_daily_url report_url_url report_referer_url].each do |helper|
      get send(helper)
      assert_redirected_to login_path, "#{helper} 應該要求登入"
    end
  end

  test '未登入也能看字數統計說明頁' do
    get reports_url
    assert_response :success
  end

  # --- 已登入但非 admin ---

  test '非 admin 看流量報表得到 403' do
    sign_in(admin: false)

    get report_daily_url
    assert_response :forbidden
  end

  test '非 admin 也能看字數統計說明頁' do
    sign_in(admin: false)

    get reports_url
    assert_response :success
  end

  # --- admin ---

  test 'admin 可以看流量報表' do
    sign_in(admin: true)

    get report_daily_url
    assert_response :success
  end

  test 'admin 可以看 group by url 與 referer 報表' do
    sign_in(admin: true)

    get report_url_url
    assert_response :success

    get report_referer_url
    assert_response :success
  end

  test 'admin 可以匯出 CSV' do
    sign_in(admin: true)

    get report_daily_url(format: 'csv')
    assert_response :success
    assert_equal 'text/csv', response.media_type
  end

  test '非 admin 不能匯出 CSV' do
    sign_in(admin: false)

    get report_daily_url(format: 'csv')
    assert_response :forbidden
  end

  test '沒有任何 visits 時流量報表照常顯示' do
    Visit.delete_all
    sign_in(admin: true)

    get report_daily_url
    assert_response :success
  end

  test '日期格式錯誤時回 400' do
    sign_in(admin: true)

    get report_url_url, params: { d1: '2026-13-45' }
    assert_response :bad_request
  end

  # --- admin 專用連結的顯示 ---

  test '未登入看不到 admin 專用報表連結' do
    get '/static_pages/report'
    assert_response :success
    assert_no_admin_links
  end

  test '非 admin 看不到 admin 專用報表連結' do
    sign_in(admin: false)

    get '/static_pages/report'
    assert_response :success
    assert_no_admin_links
  end

  test 'admin 在 sidebar 與統計報表頁都看得到報表連結' do
    sign_in(admin: true)

    get '/static_pages/report'
    assert_response :success
    assert_select '.bg-dark', text: /管理/
    [ report_daily_path, report_url_path, report_referer_path ].each do |path|
      # sidebar 與報表頁各一個
      assert_select "a[href='#{path}']", count: 2
    end
  end

  private

  def assert_no_admin_links
    [ report_daily_path, report_url_path, report_referer_path ].each do |path|
      assert_select "a[href='#{path}']", count: 0
    end
  end
end
