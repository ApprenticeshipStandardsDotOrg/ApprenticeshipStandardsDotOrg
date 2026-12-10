module Admin
  class OccupationStandardsController < Admin::ApplicationController
    before_action :find_open_ai_import, only: :new

    def new
      if @open_ai_import.present?
        occupation_standard_response = @open_ai_import.parsed_response.presence || JSON.parse(@open_ai_import.response)
        occupation_standard = OccupationStandard.from_json(occupation_standard_response)

        occupation_standard.open_ai_response = @open_ai_import.response
        occupation_standard.import_id = params[:import_id]
        authorize_resource(occupation_standard)
        render locals: {
          page: Administrate::Page::Form.new(dashboard, occupation_standard)
        }
      else
        skip_authorization
        redirect_to admin_import_path(params[:import_id]), notice: "You must prepare the document by clicking Convert with AI"
      end
    end

    def create
      occupation_standard = new_resource(resource_params)
      authorize_resource(occupation_standard)

      occupation_standard.build_open_ai_import(open_ai_import_params)

      if occupation_standard.save
        occupation_standard.published!
        occupation_standard.open_ai_import.import.archived!
        yield(occupation_standard) if block_given?
        redirect_to(
          after_resource_created_path(occupation_standard),
          notice: translate_with_resource("create.success")
        )
      else
        render :new, locals: {
          page: Administrate::Page::Form.new(dashboard, occupation_standard)
        }, status: :unprocessable_entity
      end
    end

    def sample_set_report
      authorize_resource(resource_class)

      search_term = sample_set_report_search_term
      resources = filter_resources(OccupationStandard.all, search_term: search_term)
      filename = "occupation-standards-sample-set-report-#{Time.zone.today}.csv"

      if ActiveModel::Type::Boolean.new.cast(params[:full])
        report = OccupationStandardSampleSetReport.new(resources, filters: search_term)
        send_data(report.to_csv, filename: filename, type: "text/csv")
      else
        report = OccupationStandardSampleSetScoreReport.new(resources, filters: search_term)
        self.content_type = "text/csv"
        response.headers["Content-Disposition"] = ActionDispatch::Http::ContentDisposition.format(disposition: "attachment", filename: filename)
        self.response_body = report.each_csv_line
      end
    end

    def scoped_resource
      import_preloads = [
        :open_ai_imports,
        {file_attachment: :blob},
        {parent: {parent: {parent: {parent: :parent}}}}
      ]

      OccupationStandard.includes(
        {data_imports: {import: import_preloads}},
        {occupation: :onet},
        {open_ai_import: {import: import_preloads}},
        {registration_agency: :state}
      )
    end

    def filter_resources(resources, search_term:)
      Administrate::OccupationStandardSearch.new(
        resources,
        dashboard,
        search_term
      ).run
    end

    private

    def sample_set_report_search_term
      search_terms_without_sample_set = params[:search].to_s.split.reject do |word|
        word.start_with?("sample_set:")
      end

      (search_terms_without_sample_set + ["sample_set:true"]).join(" ")
    end

    def open_ai_import_params
      {
        import_id: params[:occupation_standard][:import_id],
        response: params[:occupation_standard][:open_ai_response]
      }
    end

    def find_open_ai_import
      @open_ai_import = OpenAIImport.find_by(
        import_id: params[:import_id]
      )
    end
  end
end

module Administrate
  class OccupationStandardSearch < Search
    private

    def query_template
      super
        .split(" OR ")
        .push("LOWER(states.name) LIKE ?")
        .push("LOWER(occupations.title) LIKE ?")
        .push("occupations.rapids_code LIKE ?")
        .join(" OR ")
    end

    def query_values
      values = super
      term = values.first
      values + [term, term, term]
    end

    def search_results(resources)
      super.left_joins(registration_agency: :state).left_joins(:occupation)
    end
  end
end
