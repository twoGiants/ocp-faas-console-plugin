import {
  DocumentTitle,
  ListPageHeader,
  useActiveNamespace,
} from '@openshift-console/dynamic-plugin-sdk';
import { Alert, Bullseye, PageSection, Spinner } from '@patternfly/react-core';
import { useContext, useEffect, useState } from 'react';
import { useTranslation } from 'react-i18next';
import { useNavigate } from 'react-router';
import {
  createFunction,
  getConfigMaps,
  getProjects,
  getSecrets,
} from '../../common/clients/functionsClient';
import { UserAvatar } from '../../common/components/UserAvatar';
import { AuthContext, AuthProvider } from '../../common/context/AuthProvider';
import { errorMessage } from '../../common/errors';
import { EnvVar, K8sKeyedResource, ProjectOptions } from '../../common/types';
import { CreateFunctionForm } from './components/CreateFunctionForm';
import { CreateFunctionFormData, PlainEnvVar, ResourceEnvVar } from './types';

export default function FunctionCreatePage() {
  return (
    <AuthProvider>
      <FunctionCreatePageContent />
    </AuthProvider>
  );
}

function FunctionCreatePageContent() {
  const { t } = useTranslation('plugin__console-functions-plugin');
  const {
    isSubmitting,
    submitError,
    projectsError,
    resourcesError,
    handleSubmit,
    handleCancel,
    isAuthenticated,
    secrets,
    configMaps,
    projects,
    systemProjects,
    project,
    onProjectChange,
    projectsLoaded,
  } = useFunctionCreatePage();

  const renderContent = () => {
    if (!isAuthenticated || projectsError) return null;

    if (!projectsLoaded) {
      return (
        <Bullseye>
          <Spinner aria-label={t('Loading')} size="lg" />
        </Bullseye>
      );
    }
    return (
      <CreateFunctionForm
        secrets={secrets}
        configMaps={configMaps}
        onSubmit={handleSubmit}
        onCancel={handleCancel}
        isSubmitting={isSubmitting}
        projects={projects}
        systemProjects={systemProjects}
        project={project}
        onProjectChange={onProjectChange}
      />
    );
  };

  return (
    <>
      <DocumentTitle>{t('Create function')}</DocumentTitle>
      <ListPageHeader title={t('Create function')}>
        <UserAvatar />
      </ListPageHeader>
      <PageSection>
        {submitError && (
          <Alert variant="danger" title={t('Error creating function')} isInline>
            {submitError}
          </Alert>
        )}
        {projectsError && (
          <Alert variant="danger" title={t('Error loading projects')} isInline>
            {projectsError}
          </Alert>
        )}
        {resourcesError && (
          <Alert variant="danger" title={t('Error loading Secrets and ConfigMaps')} isInline>
            {resourcesError}
          </Alert>
        )}
        {renderContent()}
      </PageSection>
    </>
  );
}

function useFunctionCreatePage() {
  const navigate = useNavigate();
  const isAuthenticated = useContext(AuthContext).isAuthenticated;

  const {
    projects,
    systemProjects,
    loaded: projectsLoaded,
    error: projectsError,
  } = useProjectOptions();

  const [activeProject] = useActiveNamespace();
  const initialProject = resolveInitialProject(projects, systemProjects, activeProject);

  // null until the user picks a project; until then the project is the suggested one.
  const [pickedProject, setPickedProject] = useState<string | null>(null);
  const project = pickedProject ?? initialProject;

  const {
    secrets,
    configMaps,
    error: resourcesError,
    clear: clearResources,
  } = useSecretsAndConfigMaps(project);

  // Secrets and ConfigMaps are project scoped, so the old lists go the moment the project
  // changes instead of staying on offer until the new project answers.
  const onProjectChange = (newProject: string) => {
    setPickedProject(newProject);
    clearResources();
  };

  const [isSubmitting, setIsSubmitting] = useState(false);
  const [submitError, setSubmitError] = useState<string | null>(null);

  const handleSubmit = async (data: CreateFunctionFormData) => {
    setIsSubmitting(true);
    setSubmitError(null);

    try {
      await createFunction({
        name: data.name,
        runtime: data.runtime,
        registry: data.registry,
        namespace: data.project,
        branch: data.branch,
        owner: data.owner,
        repo: data.repo,
        envVars: toEnvVars(data.plainEnvVars, data.secretEnvVars, data.configMapEnvVars),
      });

      navigate('/faas');
    } catch (err) {
      setSubmitError(errorMessage(err));
    } finally {
      setIsSubmitting(false);
    }
  };

  const handleCancel = () => {
    navigate('/faas');
  };

  return {
    isSubmitting,
    submitError,
    projectsError,
    resourcesError,
    handleSubmit,
    handleCancel,
    onProjectChange,
    isAuthenticated,
    secrets,
    configMaps,
    projects,
    systemProjects,
    project,
    projectsLoaded,
  };
}

// The console's active project is suggested when it is one of the user's projects, but a
// system project is never suggested. A user with a single project gets that one.
function resolveInitialProject(
  projects: string[],
  systemProjects: string[],
  activeProject: string,
): string {
  if (activeProject && projects.includes(activeProject) && !systemProjects.includes(activeProject))
    return activeProject;
  if (projects.length === 1) return projects[0];
  return '';
}

function toEnvVars(
  plain: PlainEnvVar[],
  secrets: ResourceEnvVar[],
  configMaps: ResourceEnvVar[],
): EnvVar[] | undefined {
  const result = [
    ...plain
      .filter((e) => e.name && e.value)
      .map((e) => ({
        name: e.name,
        source: 'value' as const,
        value: e.value,
        resourceName: '',
        resourceKey: '',
      })),
    ...secrets
      .filter((e) => e.name && e.resourceName && e.resourceKey)
      .map((e) => ({
        name: e.name,
        source: 'secret' as const,
        value: '',
        resourceName: e.resourceName,
        resourceKey: e.resourceKey,
      })),
    ...configMaps
      .filter((e) => e.name && e.resourceName && e.resourceKey)
      .map((e) => ({
        name: e.name,
        source: 'configMap' as const,
        value: '',
        resourceName: e.resourceName,
        resourceKey: e.resourceKey,
      })),
  ];
  return result.length > 0 ? result : undefined;
}

// The projects the user can deploy into, as reported by the backend.
function useProjectOptions() {
  const [options, setOptions] = useState<ProjectOptions>({ projects: [], systemProjects: [] });
  const [loaded, setLoaded] = useState(false);
  const [error, setError] = useState<string>();

  useEffect(() => {
    (async () => {
      try {
        setOptions(await getProjects());
      } catch (err) {
        setError(errorMessage(err));
      } finally {
        setLoaded(true);
      }
    })();
  }, []);

  return { ...options, loaded, error };
}

interface ProjectResources {
  secrets: K8sKeyedResource[];
  configMaps: K8sKeyedResource[];
  error?: string;
}

const NO_RESOURCES: ProjectResources = { secrets: [], configMaps: [] };

// The Secrets and ConfigMaps of project. clear() empties the lists right away, so the caller
// can drop them on a project change without waiting for the new project to answer.
function useSecretsAndConfigMaps(project: string) {
  const [resources, setResources] = useState<ProjectResources>(NO_RESOURCES);

  useEffect(() => {
    if (!project) return;
    // The user can pick another project before the answer arrives, so a slow answer for an
    // earlier project must not land after the answer for the current one.
    let stale = false;

    (async () => {
      try {
        const [secrets, configMaps] = await Promise.all([
          getSecrets(project),
          getConfigMaps(project),
        ]);
        if (!stale) setResources({ secrets, configMaps });
      } catch (err) {
        if (!stale) setResources({ ...NO_RESOURCES, error: errorMessage(err) });
      }
    })();

    return () => {
      stale = true;
    };
  }, [project]);

  return { ...resources, clear: () => setResources(NO_RESOURCES) };
}
